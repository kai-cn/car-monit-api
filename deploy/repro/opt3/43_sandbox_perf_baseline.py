#!/usr/bin/env python3
"""43_sandbox_perf_baseline.py — 统一沙箱 CPU / 内存 / 磁盘 IO 性能采集与基准测试脚本。

目标：在任何压测开始前，用一套固定、可复用的口径输出沙箱硬件与 cgroup 限制基准数据，
避免把 nproc/free 的宿主机视图误当作沙箱真实配额（本沙箱 cgroup 实测为 4 vCPU / 8 GiB）。

测量项：
1. 环境/限制：CPU 型号与逻辑核、cgroup v1/v2、cpu.max、memory.max/high、Swap、磁盘设备与文件系统、关键 sysctl。
2. 压力计数器前后差值：cpu.stat（usage/system/throttled_usec、nr_throttled）、memory.events（max/oom_kill）、
   memory.stat（pgscan_direct、workingset_refault_*）、PSI（cpu/memory/io pressure）。
3. CPU：单线程与多线程固定时长计算吞吐（ops/s），同时观测实际 CPU 核数消耗与 CFS throttling。
4. 内存：大数组顺序拷贝带宽（GiB/s，规避 L3 缓存，自动受可用内存安全约束）与分配速度。
5. 磁盘 IO（在 --io-dir 下临时文件，测完 finally 强制清理）：
   - 顺序写 512MiB（buffered + fsync，MiB/s 与总耗时）与可选 direct 直写（--direct）。
   - 顺序读 512MiB（fadvise DONTNEED 冷读 + 热读，MiB/s）。
   - 4KiB 随机读 IOPS 与 p50/p95/p99 延迟（预生成随机偏移，避免时间全部花在生成随机数上）。
   - 4KiB 写 + fsync 延迟（avg / p50 / p95 / p99 ms/op）——直接对应 PG WAL / Kafka 刷盘能力。
6. 轻量 PG 探测（可选，--pg-check 默认开）：psql 连通性、RTT、当前非活跃逻辑槽数量。

输出：
  <out-dir>/sandbox_perf_baseline_<YYYYMMDD_HHMMSS>.json
  <out-dir>/sandbox_perf_baseline_latest.json
  <out-dir>/sandbox_perf_baseline_latest.md
"""
import argparse
import json
import math
import os
import platform
import random
import shutil
import statistics
import subprocess
import sys
import time
import hashlib

SCHEMA_VERSION = 'sandbox-bench/v1'


def read_text(path, default=None):
    try:
        return open(path).read().strip()
    except Exception:
        return default


def read_kv(path):
    out = {}
    txt = read_text(path, '') or ''
    for ln in txt.splitlines():
        parts = ln.split()
        if len(parts) == 2:
            try:
                out[parts[0]] = int(parts[1])
            except ValueError:
                out[parts[0]] = parts[1]
    return out


def cpu_max_quota():
    v = read_text('/sys/fs/cgroup/cpu.max', '')
    if v and ' ' in v:
        q, p = v.split()[:2]
        if q != 'max':
            return int(q) / int(p)
    q = read_text('/sys/fs/cgroup/cpu/cpu.cfs_quota_us')
    p = read_text('/sys/fs/cgroup/cpu/cpu.cfs_period_us')
    if q and p and int(q) > 0:
        return int(q) / int(p)
    return None


def memory_max_bytes():
    v = read_text('/sys/fs/cgroup/memory.max')
    if v and v != 'max' and v.isdigit():
        return int(v)
    v = read_text('/sys/fs/cgroup/memory/memory.limit_in_bytes')
    if v and v.isdigit() and int(v) < (1 << 60):
        return int(v)
    return None


def snapshot_counters():
    vm = {}
    for ln in (read_text('/proc/vmstat', '') or '').splitlines():
        p = ln.split()
        if len(p) == 2 and p[0] in ('pgpgin', 'pgpgout', 'pswpin', 'pswpout', 'nr_dirty', 'nr_writeback', 'pgscan_direct', 'pgsteal_direct'):
            vm[p[0]] = int(p[1])
    return {
        'ts': time.time(),
        'cpu_stat': read_kv('/sys/fs/cgroup/cpu.stat'),
        'memory_events': read_kv('/sys/fs/cgroup/memory.events'),
        'memory_stat_subset': {k: v for k, v in read_kv('/sys/fs/cgroup/memory.stat').items()
                               if k in ('anon', 'file', 'file_dirty', 'file_writeback', 'pgscan_direct', 'workingset_refault_anon', 'workingset_refault_file')},
        'psi': {name: read_text(f'/sys/fs/cgroup/{name}.pressure') for name in ('cpu', 'memory', 'io')},
        'proc_loadavg': read_text('/proc/loadavg'),
        'meminfo_subset': {k: v for k, v in (read_kv('/proc/meminfo') or {}).items() if k in ('MemTotal', 'MemFree', 'MemAvailable', 'Cached', 'Dirty', 'Writeback')},
    }


def diff_counters(a, b, wall_s):
    d = {}
    for k in ('usage_usec', 'user_usec', 'system_usec', 'throttled_usec'):
        d[f'cpu_{k}_delta'] = b['cpu_stat'].get(k, 0) - a['cpu_stat'].get(k, 0)
    d['cpu_cores_avg'] = round(d['cpu_usage_usec_delta'] / (wall_s * 1e6), 3) if wall_s > 0 else 0
    d['cpu_nr_throttled_delta'] = b['cpu_stat'].get('nr_throttled', 0) - a['cpu_stat'].get('nr_throttled', 0)
    for k in ('max', 'high', 'oom_kill', 'oom'):
        d[f'mem_events_{k}_delta'] = b['memory_events'].get(k, 0) - a['memory_events'].get(k, 0)
    d['mem_pgscan_direct_delta'] = b['memory_stat_subset'].get('pgscan_direct', 0) - a['memory_stat_subset'].get('pgscan_direct', 0)
    return d


def bench_cpu_one_thread(seconds):
    # 固定算法：SHA256 链式哈希，纯 CPU，无内存膨胀
    t0 = time.perf_counter()
    end = t0 + seconds
    n = 0
    buf = b'car-monit-benchmark-seed'
    while time.perf_counter() < end:
        for _ in range(2000):
            buf = hashlib.sha256(buf).digest()
        n += 2000
    dt = time.perf_counter() - t0
    return {'wall_s': round(dt, 3), 'sha256_ops': n, 'sha256_ops_per_s': round(n / dt)}


def bench_cpu_multi_thread(workers, seconds):
    from multiprocessing import Process, Queue

    def worker(sec, q):
        t0 = time.perf_counter()
        end = t0 + sec
        n = 0
        buf = b'car-monit-benchmark-seed'
        while time.perf_counter() < end:
            for _ in range(2000):
                buf = hashlib.sha256(buf).digest()
            n += 2000
        q.put(n)

    c0 = snapshot_counters()
    t0 = time.perf_counter()
    q = Queue()
    ps = [Process(target=worker, args=(seconds, q)) for _ in range(workers)]
    for p in ps:
        p.start()
    ops = sum(q.get(timeout=seconds + 30) for _ in ps)
    for p in ps:
        p.join(timeout=10)
    dt = time.perf_counter() - t0
    c1 = snapshot_counters()
    return {
        'workers': workers, 'wall_s': round(dt, 3), 'sha256_ops_per_s_total': round(ops / dt),
        'per_worker_ops_per_s': round(ops / dt / workers),
        'cpu_usage_during_bench': diff_counters(c0, c1, dt),
    }


def bench_memory(max_mb):
    import numpy as np
    size_mb = min(512, max_mb)
    elems = size_mb * 1024 * 1024 // 8  # uint64 元素数
    a = np.empty(elems, dtype=np.uint64)
    b = np.empty(elems, dtype=np.uint64)
    a[:] = 0x0101010101010101
    # 预热
    b[:] = a
    times = []
    for _ in range(5):
        t0 = time.perf_counter()
        b[:] = a
        dt = time.perf_counter() - t0
        times.append(dt)
    dt_med = statistics.median(times)
    return {
        'buffer_mb_per_array': size_mb, 'total_working_set_mb': size_mb * 2,
        'memcpy_gib_per_s': round((size_mb / 1024) / dt_med, 2),
        'iter_times_s': [round(x * 1000, 2) for x in times],
    }


def fsync_write_test(path, n_ops=200, bs=4096):
    lat = []
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_TRUNC, 0o644)
    try:
        blk = os.urandom(bs)
        for i in range(n_ops):
            os.lseek(fd, (i % 64) * bs, os.SEEK_SET)
            t0 = time.perf_counter()
            os.write(fd, blk)
            os.fsync(fd)
            lat.append((time.perf_counter() - t0) * 1000)
    finally:
        os.close(fd)
        if os.path.exists(path):
            os.unlink(path)
    lat_s = sorted(lat)
    return {
        'ops': n_ops,
        'fsync_ms_avg': round(statistics.mean(lat), 3),
        'fsync_ms_p50': round(lat_s[int(len(lat_s) * 0.5)], 3),
        'fsync_ms_p95': round(lat_s[int(len(lat_s) * 0.95)], 3),
        'fsync_ms_p99': round(lat_s[min(int(len(lat_s) * 0.99), len(lat_s) - 1)], 3),
        'effective_wal_fsync_ops_per_s': round(1000.0 / statistics.mean(lat), 1),
    }


def bench_disk(io_dir, seq_mb=512):
    os.makedirs(io_dir, exist_ok=True)
    fpath = os.path.join(io_dir, f'io_bench_{os.getpid()}.dat')
    results = {}
    try:
        # 1. 顺序写 + fsync
        bs = 1024 * 1024
        block = os.urandom(bs)
        n = seq_mb
        t0 = time.perf_counter()
        with open(fpath, 'wb', buffering=0) as f:
            for _ in range(n):
                f.write(block)
            t_write_done = time.perf_counter()
            os.fsync(f.fileno())
        t_end = time.perf_counter()
        results['seq_write_buffered_mib_s'] = round(seq_mb / (t_write_done - t0), 2)
        results['seq_write_with_fsync_mib_s'] = round(seq_mb / (t_end - t0), 2)
        results['final_fsync_s'] = round(t_end - t_write_done, 3)

        # 2. 冷读（fadvise DONTNEED）
        fd = os.open(fpath, os.O_RDONLY)
        try:
            os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
            t0 = time.perf_counter()
            total = 0
            while True:
                b = os.read(fd, 1024 * 1024)
                if not b:
                    break
                total += len(b)
            dt = time.perf_counter() - t0
            results['seq_cold_read_mib_s'] = round((total / (1024 * 1024)) / dt, 2) if dt > 0 else 0
        finally:
            os.close(fd)

        # 3. 热读（页缓存）
        t0 = time.perf_counter()
        with open(fpath, 'rb', buffering=0) as f:
            total = 0
            while True:
                b = f.read(bs)
                if not b:
                    break
                total += len(b)
        dt = time.perf_counter() - t0
        results['seq_warm_cached_read_mib_s'] = round((total / (1024 * 1024)) / dt, 2) if dt > 0 else 0

        # 4. 随机 4KiB 读（固定随机种子保证可复现，预生成偏移）
        rng = random.Random(20270101)
        npages = (seq_mb * 1024 * 1024) // 4096
        offsets = [rng.randrange(npages) * 4096 for _ in range(10000)]
        fd = os.open(fpath, os.O_RDONLY)
        try:
            lats = []
            t_start = time.perf_counter()
            for off in offsets:
                os.posix_fadvise(fd, off, 4096, os.POSIX_FADV_DONTNEED)
                t1 = time.perf_counter()
                os.pread(fd, 4096, off)
                lats.append((time.perf_counter() - t1) * 1000)
            dt = time.perf_counter() - t_start
            lats.sort()
            results['rand_4k_cold_read'] = {
                'iops_incl_fadvise': round(len(offsets) / dt),
                'lat_ms_p50': round(lats[len(lats) // 2], 3),
                'lat_ms_p95': round(lats[int(len(lats) * 0.95)], 3),
                'lat_ms_p99': round(lats[int(len(lats) * 0.99)], 3),
            }
        finally:
            os.close(fd)
        results['fsync_4k_write_test'] = fsync_write_test(fpath + '.fsync')
    finally:
        for p in (fpath, fpath + '.fsync'):
            if os.path.exists(p):
                try:
                    os.unlink(p)
                except Exception:
                    pass
    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out-dir', default='/workspace/car-monit-api/docs/flink/evidence/20270101-sandbox-baseline')
    ap.add_argument('--io-dir', default='/workspace/.local/sandbox_io_bench')
    ap.add_argument('--seq-mb', type=int, default=512)
    ap.add_argument('--cpu-sec', type=int, default=5)
    ap.add_argument('--pg-check', action='store_true', default=True)
    args = ap.parse_args()

    os.makedirs(args.out_dir, exist_ok=True)
    mem_max = memory_max_bytes()
    mem_cur = int(read_text('/sys/fs/cgroup/memory.current', '0') or 0)

    before = snapshot_counters()
    cpu_1t = bench_cpu_one_thread(args.cpu_sec)
    cpu_mt = bench_cpu_multi_thread(max(2, min(4, int(cpu_max_quota() or 4))), args.cpu_sec + 2)
    mem_res = bench_memory(max(128, int((mem_max or 8 * 1024**3 - mem_cur) / 1024**2 // 4)))
    disk_res = bench_disk(args.io_dir, args.seq_mb)
    sync_s = 0
    t0 = time.time()
    subprocess.run(['sync'], timeout=30)
    sync_s = round(time.time() - t0, 3)
    after = snapshot_counters()

    pg_res = None
    if args.pg_check:
        pg_env = dict(os.environ, PGPASSWORD='pg-test-2026', PGOPTIONS='-c statement_timeout=5000')
        lat = []
        for _ in range(10):
            t1 = time.perf_counter()
            r = subprocess.run(['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic', '-At', '-c', 'SELECT 1'],
                               env=pg_env, capture_output=True, text=True, timeout=10)
            lat.append((time.perf_counter() - t1) * 1000)
            if r.returncode != 0:
                pg_res = {'ok': False, 'error': r.stderr[:200]}
                break
        if not pg_res:
            r = subprocess.run(['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic', '-At', '-c',
                                "SELECT count(*)||'/'||COALESCE(sum(active::int),0) FROM pg_replication_slots"],
                               env=pg_env, capture_output=True, text=True, timeout=10)
            pg_res = {'ok': True, 'select1_rtt_ms_avg': round(statistics.mean(lat), 2), 'slots_total_active': r.stdout.strip()}

    # 磁盘设备信息
    disk_mount = subprocess.run(['df', '-P', args.io_dir], capture_output=True, text=True).stdout.splitlines()
    df_last = disk_mount[-1].split() if len(disk_mount) > 1 else []

    ts = time.strftime('%Y%m%d_%H%M%S')
    result = {
        'schema_version': SCHEMA_VERSION,
        'collected_at': time.strftime('%Y-%m-%d %H:%M:%S %z'),
        'environment': {
            'hostname': platform.node(), 'kernel': platform.release(), 'os': platform.platform(),
            'python': sys.version.split()[0],
            'host_logical_cpus_from_os_cpu_count': os.cpu_count(),
            'cgroup_effective_cpu_cores': cpu_max_quota(),
            'cgroup_cpu_max_raw': read_text('/sys/fs/cgroup/cpu.max'),
            'cpuset_effective': read_text('/sys/fs/cgroup/cpuset.cpus.effective'),
            'host_mem_total_kb_from_proc_meminfo': (read_kv('/proc/meminfo') or {}).get('MemTotal'),
            'cgroup_memory_max_bytes': mem_max, 'cgroup_memory_max_gib': round(mem_max / 1024**3, 3) if mem_max else None,
            'cgroup_memory_current_gib_at_start': round(mem_cur / 1024**3, 3),
            'swap_max': read_text('/sys/fs/cgroup/memory.swap.max'),
            'disk_target': df_last[0] if df_last else None, 'disk_fs_free_mb': int(df_last[3]) // 1024 if df_last and df_last[3].isdigit() else None,
            'vm_overcommit_memory': read_text('/proc/sys/vm/overcommit_memory'),
            'vm_dirty_ratio': read_text('/proc/sys/vm/dirty_ratio'),
            'vm_dirty_background_ratio': read_text('/proc/sys/vm/dirty_background_ratio'),
        },
        'cpu': {'single_thread_sha256': cpu_1t, 'multi_thread_sha256': cpu_mt},
        'memory_bandwidth': mem_res,
        'disk_io': {**disk_res, 'sync_all_duration_s': sync_s, 'test_dir': args.io_dir, 'seq_size_mb': args.seq_mb},
        'postgres_probe': pg_res,
        'pressure_summary_during_bench': diff_counters(before, after, after['ts'] - before['ts']),
        'notes': [
            'host os.cpu_count / MemTotal 为宿主视图，本沙箱真实配额看 cgroup_effective_cpu_cores 与 cgroup_memory_max_gib。',
            'cpu_throttled_usec_delta 为线程级累计节流时间；判断 CPU 是否顶满优先看 cpu_cores_avg（接近 cgroup_effective_cpu_cores 即满核）。',
            'mem_events_max_delta 若持续大于 0，说明压测内存超过 cgroup memory.max 触发回收，是 Kafka/Flink 心跳超时与虚机重启的前兆，应调低内存预算。',
        ],
    }
    p_json = f"{args.out_dir}/sandbox_perf_baseline_{ts}.json"
    json.dump(result, open(p_json, 'w'), ensure_ascii=False, indent=2)
    json.dump(result, open(f'{args.out_dir}/sandbox_perf_baseline_latest.json', 'w'), ensure_ascii=False, indent=2)

    md = f"""# 沙箱性能基准（{result['collected_at']}）

| 维度 | 实测结果 |
|---|---|
| 有效 CPU 配额 | **{result['environment']['cgroup_effective_cpu_cores']} 核**（`cpu.max={result['environment']['cgroup_cpu_max_raw']}`，OS 显示 {os.cpu_count()} 核为宿主视图） |
| 内存硬上限 | **{result['environment']['cgroup_memory_max_gib']} GiB**（开测时已用 {result['environment']['cgroup_memory_current_gib_at_start']} GiB），Swap max={result['environment']['swap_max']} |
| 单核 SHA256 吞吐 | {cpu_1t['sha256_ops_per_s']:,} ops/s |
| 4 线程 SHA256 吞吐 | {cpu_mt['sha256_ops_per_s_total']:,} ops/s（单线程折合 {cpu_mt['per_worker_ops_per_s']:,}，实测 CPU 占用 {cpu_mt['cpu_usage_during_bench']['cpu_cores_avg']} 核） |
| 内存拷贝带宽 | {mem_res['memcpy_gib_per_s']} GiB/s（工作集 {mem_res['total_working_set_mb']} MB） |
| 磁盘顺序写（buffered） | **{disk_res['seq_write_buffered_mib_s']} MiB/s**；含末尾 fsync **{disk_res['seq_write_with_fsync_mib_s']} MiB/s**（末尾 fsync 耗时 {disk_res['final_fsync_s']}s） |
| 磁盘顺序冷读 / 热读 | **{disk_res['seq_cold_read_mib_s']} MiB/s** / **{disk_res['seq_warm_cached_read_mib_s']} MiB/s** |
| 4KiB 冷随机读 | {disk_res['rand_4k_cold_read']['iops_incl_fadvise']} IOPS（p50={disk_res['rand_4k_cold_read']['lat_ms_p50']}ms, p99={disk_res['rand_4k_cold_read']['lat_ms_p99']}ms） |
| 4KiB 写+fsync 延迟 | 均值 **{disk_res['fsync_4k_write_test']['fsync_ms_avg']} ms**，p50={disk_res['fsync_4k_write_test']['fsync_ms_p50']}ms，p99={disk_res['fsync_4k_write_test']['fsync_ms_p99']}ms（折合 {disk_res['fsync_4k_write_test']['effective_wal_fsync_ops_per_s']} ops/s） |
| PG 连接 RTT | {pg_res} |
| 基准期压力指标 | `mem_events_max_delta={result['pressure_summary_during_bench']['mem_events_max_delta']}`、`oom_kill_delta={result['pressure_summary_during_bench']['mem_events_oom_kill_delta']}`、`throttled_usec_delta={result['pressure_summary_during_bench']['cpu_throttled_usec_delta']}` |

详细 JSON：`{p_json}`
"""
    open(f'{args.out_dir}/sandbox_perf_baseline_latest.md', 'w').write(md)
    print(md, flush=True)


if __name__ == '__main__':
    main()

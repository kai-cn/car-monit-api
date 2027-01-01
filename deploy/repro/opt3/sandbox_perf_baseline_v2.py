#!/usr/bin/env python3
"""sandbox_perf_baseline_v2.py — 沙箱 CPU / 内存 / 磁盘 IO 基准（v2）

v2 相对 v1 的关键改动：
1. IO 全部走真 fio（/usr/bin/fio，避开 pyenv 的 fiona shim），低并发 QD1 + 高并发 QD32×4 两组；
2. 默认 direct=1；多轮取中位数（--rounds，默认 2）；文件 ≥2 GiB（避免 P 的 512MB 坑）；
3. 环境补 boot_id / 块设备 / overlay upperdir / /dev/shm / Docker 状态 / loadavg；
4. PSI 解析 total= 做差值；内存上限按 (mem_max - mem_cur)/4 计算；
5. --pg-check 默认 False；--direct 默认 True（可用 --no-direct 关）；
6. fio 不可用时降级：dd direct 顺序 + Python 串行随机，高并发标 None。
"""
import argparse, json, os, platform, re, shutil, statistics, subprocess, sys, time
from multiprocessing import Process, Queue

SCHEMA_VERSION = "sandbox-bench/v2"
PCT_LIST = "50:90:95:99:99.9:99.99"


# ---------- 基础工具 ----------

def read_text(path, default=None):
    try:
        return open(path).read().strip()
    except Exception:
        return default


def read_kv(path):
    out = {}
    for ln in (read_text(path, "") or "").splitlines():
        p = ln.split()
        if len(p) == 2:
            try:
                out[p[0]] = int(p[1])
            except ValueError:
                out[p[0]] = p[1]
    return out


def parse_psi_total(text):
    m = re.search(r"total=(\d+)", text or "")
    return int(m.group(1)) if m else None


def sh(cmd, timeout=60, env=None):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)
        return r.returncode, r.stdout, r.stderr
    except Exception as e:
        return -1, "", str(e)


# ---------- cgroup / 环境 ----------

def cpu_max_quota():
    v = read_text("/sys/fs/cgroup/cpu.max", "")
    if v and " " in v:
        q, p = v.split()[:2]
        if q != "max":
            return int(q) / int(p)
    q = read_text("/sys/fs/cgroup/cpu/cpu.cfs_quota_us")
    p = read_text("/sys/fs/cgroup/cpu/cpu.cfs_period_us")
    if q and p and int(q) > 0:
        return int(q) / int(p)
    return None


def memory_max_bytes():
    v = read_text("/sys/fs/cgroup/memory.max")
    if v and v != "max" and v.isdigit():
        return int(v)
    v = read_text("/sys/fs/cgroup/memory/memory.limit_in_bytes")
    if v and v.isdigit() and int(v) < (1 << 60):
        return int(v)
    return None


def collect_environment(io_dir):
    mem_max = memory_max_bytes()
    mem_cur = int(read_text("/sys/fs/cgroup/memory.current", "0") or 0)
    env = {
        "hostname": platform.node(),
        "kernel": platform.release(),
        "os": platform.platform(),
        "boot_id": read_text("/proc/sys/kernel/random/boot_id"),
        "loadavg_at_start": read_text("/proc/loadavg"),
        "host_logical_cpus": os.cpu_count(),
        "cgroup_effective_cpu_cores": cpu_max_quota(),
        "cgroup_cpu_max_raw": read_text("/sys/fs/cgroup/cpu.max"),
        "cgroup_v1_quota": read_text("/sys/fs/cgroup/cpu/cpu.cfs_quota_us"),
        "cgroup_memory_max_gib": round(mem_max / 1024**3, 3) if mem_max else None,
        "cgroup_memory_current_gib_at_start": round(mem_cur / 1024**3, 3),
        "host_mem_total_kb": (read_kv("/proc/meminfo") or {}).get("MemTotal"),
        "swap_max": read_text("/sys/fs/cgroup/memory.swap.max"),
        "nproc_cmd": sh(["nproc"])[1].strip(),
        "lscpu_model": next((l.split(":", 1)[1].strip()
                             for l in sh(["lscpu"])[1].splitlines()
                             if l.startswith("Model name")), None),
    }

    # 磁盘：df + stat -f + mountinfo upperdir
    df = sh(["df", "-P", io_dir])[1].splitlines()
    if len(df) > 1:
        parts = df[-1].split()
        env["disk_target_dev"] = parts[0]
        env["disk_fs_free_gib"] = round(int(parts[3]) / 1024 / 1024, 2) if parts[3].isdigit() else None
        env["disk_fs_used_pct"] = parts[4]
    st = sh(["stat", "-f", "-c", "%T", io_dir])[1].strip()
    env["disk_fs_type"] = st or None

    mountinfo = read_text("/proc/self/mountinfo", "") or ""
    upperdir = re.search(r"upperdir=([^,\s]+)", mountinfo)
    env["overlay_upperdir"] = upperdir.group(1) if upperdir else None
    # 块设备列表（含 major:minor）
    env["lsblk"] = sh(["lsblk", "-o", "NAME,SIZE,FSTYPE,MOUNTPOINT"])[1].strip()[:2000]

    # /dev/shm
    shm = sh(["df", "-P", "/dev/shm"])[1].splitlines()
    env["dev_shm_gib"] = (round(int(shm[-1].split()[1]) / 1024 / 1024, 2)
                          if len(shm) > 1 and shm[-1].split()[1].isdigit() else None)

    # Docker 容器状态
    rc, out, _ = sh(["docker", "ps", "-a", "--format", "{{.Names}} {{.Status}}"])
    env["docker_containers"] = out.strip().splitlines() if rc == 0 and out.strip() else []

    # fio 探测
    env["fio_path"] = find_fio()
    env["fio_version"] = sh([env["fio_path"], "--version"])[1].strip() if env["fio_path"] else None
    return env


def find_fio():
    """只认真 fio：--version 输出含 fio-<ver>，不是 fiona。"""
    cands = ["/usr/bin/fio", "/usr/local/bin/fio", shutil.which("fio") or ""]
    for p in cands:
        if not p or not os.path.exists(p):
            continue
        _, out, err = sh([p, "--version"], timeout=5)
        txt = (out + err).lower()
        if "fio-" in txt and "fiona" not in txt:
            return p
    return None


# ---------- 计数器 ----------

def snapshot_counters():
    return {
        "ts": time.time(),
        "cpu_stat": read_kv("/sys/fs/cgroup/cpu.stat"),
        "memory_events": read_kv("/sys/fs/cgroup/memory.events"),
        "memory_stat": {k: v for k, v in read_kv("/sys/fs/cgroup/memory.stat").items()
                        if k in ("anon", "file", "file_dirty", "file_writeback",
                                 "pgscan_direct", "workingset_refault_file")},
        "psi_io_total": parse_psi_total(read_text("/sys/fs/cgroup/io.pressure", "")),
        "psi_cpu_total": parse_psi_total(read_text("/sys/fs/cgroup/cpu.pressure", "")),
        "psi_mem_total": parse_psi_total(read_text("/sys/fs/cgroup/memory.pressure", "")),
        "loadavg": read_text("/proc/loadavg"),
    }


def diff_counters(a, b, wall_s):
    d = {}
    for k in ("usage_usec", "system_usec", "throttled_usec"):
        d[f"cpu_{k}_delta"] = b["cpu_stat"].get(k, 0) - a["cpu_stat"].get(k, 0)
    d["cpu_cores_avg"] = round(d["cpu_usage_usec_delta"] / (wall_s * 1e6), 3) if wall_s > 0 else 0
    d["cpu_nr_throttled_delta"] = b["cpu_stat"].get("nr_throttled", 0) - a["cpu_stat"].get("nr_throttled", 0)
    for k in ("max", "oom_kill"):
        d[f"mem_events_{k}_delta"] = b["memory_events"].get(k, 0) - a["memory_events"].get(k, 0)
    d["mem_pgscan_direct_delta"] = b["memory_stat"].get("pgscan_direct", 0) - a["memory_stat"].get("pgscan_direct", 0)
    for name in ("io", "cpu", "mem"):
        da = a.get(f"psi_{name}_total")
        db = b.get(f"psi_{name}_total")
        d[f"psi_{name}_total_delta"] = (db - da) if (da is not None and db is not None) else None
    return d


# ---------- CPU ----------

def _sha_worker(sec, q):
    import hashlib
    t0 = time.perf_counter(); end = t0 + sec; n = 0
    buf = b"sandbox-benchmark-seed"
    while time.perf_counter() < end:
        for _ in range(2000):
            buf = hashlib.sha256(buf).digest()
        n += 2000
    q.put(n)


def bench_cpu(workers, sec):
    c0 = snapshot_counters(); t0 = time.perf_counter()
    if workers == 1:
        import hashlib
        buf = b"sandbox-benchmark-seed"; n = 0; end = time.perf_counter() + sec
        while time.perf_counter() < end:
            for _ in range(2000):
                buf = hashlib.sha256(buf).digest()
            n += 2000
        ops = n
    else:
        q = Queue()
        ps = [Process(target=_sha_worker, args=(sec, q)) for _ in range(workers)]
        for p in ps: p.start()
        ops = sum(q.get(timeout=sec + 60) for _ in ps)
        for p in ps: p.join(timeout=10)
    dt = time.perf_counter() - t0
    return {
        "workers": workers, "wall_s": round(dt, 2),
        "ops_per_s_total": round(ops / dt),
        "ops_per_s_per_worker": round(ops / dt / workers),
        "cpu_during": diff_counters(c0, snapshot_counters(), dt),
    }


# ---------- 内存 ----------

def bench_memory(size_mb):
    try:
        import numpy as np
    except ImportError:
        return {"skipped": "numpy not available"}
    elems = size_mb * 1024 * 1024 // 8
    a = np.empty(elems, dtype=np.uint64); b = np.empty(elems, dtype=np.uint64)
    a[:] = 0x0101010101010101; b[:] = a
    times = []
    for _ in range(5):
        t0 = time.perf_counter(); b[:] = a; times.append(time.perf_counter() - t0)
    dt = statistics.median(times)
    # 分配速度
    t0 = time.perf_counter(); c = np.empty(elems, dtype=np.uint64); c[:] = 1
    alloc_s = time.perf_counter() - t0
    return {
        "buffer_mb_per_array": size_mb,
        "total_working_set_mb": size_mb * 2,
        "memcpy_gib_s": round((size_mb / 1024) / dt, 2),
        "alloc_gib_s": round((size_mb / 1024) / alloc_s, 2),
        "iter_times_ms": [round(x * 1000, 2) for x in times],
    }


# ---------- fio 路径 ----------

def _fio_cmd(fio, name, filename, size, bs, rw, direct, iodepth, numjobs, runtime,
             extra=None):
    cmd = [fio, f"--name={name}", f"--filename={filename}",
           f"--size={size}", f"--bs={bs}", f"--rw={rw}",
           f"--direct={1 if direct else 0}", "--ioengine=libaio",
           f"--iodepth={iodepth}", f"--numjobs={numjobs}",
           f"--runtime={runtime}", "--time_based", "--group_reporting",
           "--norandommap", "--randrepeat=0",
           "--output-format=json", f"--percentile_list={PCT_LIST}"]
    if extra:
        cmd.extend(extra)
    return cmd


def _parse_fio(stdout, mode):
    """解析 fio JSON，返回扁平 dict（含 clat p50..p99.99）。mode: 'read' | 'write' | 'mixed'。"""
    try:
        data = json.loads(stdout)
    except Exception as e:
        return {"error": f"json parse: {e}", "stdout_head": stdout[:200]}
    jobs = data.get("jobs", [])
    if not jobs:
        return {"error": "no jobs"}
    # group_reporting 合并后通常只有一个 job
    j = jobs[0]
    def _one(mkey):
        m = j.get(mkey, {})
        clat = m.get("clat_ns", {})
        pct = clat.get("percentile", {}) or {}
        def gp(p):
            for k in (f"{p:.6f}", f"{p:.2f}", str(p)):
                if k in pct:
                    return pct[k]
            return None
        return {
            "iops": m.get("iops"),
            "bw_mib_s": round(m.get("bw_bytes", 0) / 1024 / 1024, 2),
            "clat_ms_mean": round(clat.get("mean", 0) / 1e6, 3),
            "clat_ms_p50": round((gp(50) or 0) / 1e6, 3),
            "clat_ms_p95": round((gp(95) or 0) / 1e6, 3),
            "clat_ms_p99": round((gp(99) or 0) / 1e6, 3),
            "clat_ms_p999": round((gp(99.9) or 0) / 1e6, 3),
            "clat_ms_p9999": round((gp(99.99) or 0) / 1e6, 3),
        }
    if mode == "mixed":
        return {"read": _one("read"), "write": _one("write")}
    return _one(mode)


def _median_over_rounds(runs):
    """runs: list[dict]；对每个数值 key 取中位数。"""
    if not runs:
        return None
    if len(runs) == 1:
        return runs[0]
    out = {}
    keys = set()
    for r in runs:
        for k, v in r.items():
            if isinstance(v, (int, float)) and v is not None:
                keys.add(k)
    for k in sorted(keys):
        vals = [r[k] for r in runs if isinstance(r.get(k), (int, float))]
        if vals:
            out[k] = round(statistics.median(vals), 3)
            out[f"{k}__min"] = round(min(vals), 3)
            out[f"{k}__max"] = round(max(vals), 3)
    return out


def bench_disk_fio(fio, io_dir, size_gb, runtime, rounds, direct):
    os.makedirs(io_dir, exist_ok=True)
    size_low = f"{size_gb}G"
    size_high = f"{max(1, size_gb // 4)}G"  # 4 job 分摊
    cases = [
        # (key, name, size, bs, rw, iodepth, numjobs, extra)
        ("seq_read_1m_qd16",     "seq_r",  size_low,  "1M", "read",    16, 1, None),
        ("seq_write_1m_qd16",    "seq_w",  size_low,  "1M", "write",   16, 1, ["--end_fsync=1"]),
        ("rand_read_4k_qd1",     "rr_q1",  size_low,  "4k", "randread", 1, 1, None),
        ("rand_read_4k_qd32x4",  "rr_q32", size_high, "4k", "randread", 32, 4, None),
        ("rand_write_4k_qd1",    "rw_q1",  size_low,  "4k", "randwrite", 1, 1, None),
        ("rand_write_4k_qd32x4", "rw_q32", size_high, "4k", "randwrite", 32, 4, None),
        ("rand_mix_4k_qd32x4",   "mix",    size_high, "4k", "randrw",   32, 4, ["--rwmixread=70"]),
        ("fsync_4k_qd1",         "fsync",  "256M",     "4k", "randwrite", 1, 1, ["--fsync=1", "--ioengine=psync"]),
    ]
    out = {"fio_path": fio, "direct": direct, "rounds": rounds,
           "runtime_s": runtime, "size_gb": size_gb, "cases": {}}
    for key, name, size, bs, rw, iod, nj, extra in cases:
        fname = os.path.join(io_dir, f"fio_{name}")
        rounds_data = []
        for rnd in range(rounds):
            cmd = _fio_cmd(fio, name, fname, size, bs, rw, direct, iod, nj, runtime, extra)
            rc, so, se = sh(cmd, timeout=runtime + 120)
            if rc != 0:
                rounds_data.append({"error": f"rc={rc}", "stderr": se[:200]})
                continue
            mode = "mixed" if rw == "randrw" else ("read" if "read" in rw and "write" not in rw else "write")
            rounds_data.append(_parse_fio(so, mode))
        if rounds_data and all("error" not in x for x in rounds_data):
            if rw == "randrw":
                out["cases"][key] = {
                    "read": _median_over_rounds([x["read"] for x in rounds_data]),
                    "write": _median_over_rounds([x["write"] for x in rounds_data]),
                    "rounds": rounds,
                }
            else:
                out["cases"][key] = _median_over_rounds(rounds_data)
        else:
            out["cases"][key] = {"error": "one or more rounds failed",
                                 "detail": rounds_data[:2]}
        # 清理 fio 文件（fio 默认 unlink=1，但 numjobs>1 会留后缀文件）
        for f in os.listdir(io_dir):
            if f.startswith(f"fio_{name}"):
                try:
                    os.unlink(os.path.join(io_dir, f))
                except OSError:
                    pass
    return out


# ---------- 降级路径（无 fio） ----------

def bench_disk_fallback(io_dir, size_mb=512):
    """dd direct + Python 串行随机；高并发标 None。"""
    os.makedirs(io_dir, exist_ok=True)
    f = os.path.join(io_dir, f"fallback_{os.getpid()}.dat")
    res = {"note": "fio unavailable; fallback: dd direct seq + Python serial rand; high-QD NOT MEASURED",
           "direct": True}
    try:
        # dd direct 顺序写 / 读
        for label, cmd in [
            ("seq_write_direct_mib_s", ["dd", "if=/dev/zero", f"of={f}", f"bs=1M", f"count={size_mb}", "oflag=direct"]),
            ("seq_read_direct_mib_s",  ["dd", f"if={f}", "of=/dev/null", "bs=1M", "iflag=direct"]),
        ]:
            rc, so, se = sh(cmd, timeout=300)
            m = re.search(r"([\d.]+)\s+MB/s", se)
            res[label] = float(m.group(1)) if m else None
        # Python 串行随机读（O_DIRECT，只读）
        fd = os.open(f, os.O_RDONLY | os.O_DIRECT)
        try:
            import random
            rng = random.Random(42)
            nbytes = size_mb * 1024 * 1024
            lats = []
            t0 = time.perf_counter()
            for _ in range(2000):
                off = rng.randrange(0, nbytes, 4096)
                t1 = time.perf_counter()
                os.pread(fd, 4096, off)
                lats.append((time.perf_counter() - t1) * 1000)
            dt = time.perf_counter() - t0
            lats.sort()
            res["rand_4k_read_qd1"] = {
                "iops": round(2000 / dt),
                "p50_ms": round(lats[len(lats) // 2], 3),
                "p99_ms": round(lats[int(len(lats) * 0.99)], 3),
            }
        finally:
            os.close(fd)
        res["rand_4k_write_qd1"] = None   # O_DIRECT 写需对齐 buffer，降级路径不测
        res["high_qd"] = None             # 需要 fio
    finally:
        if os.path.exists(f):
            try: os.unlink(f)
            except OSError: pass
    return res


# ---------- PG ----------

def probe_pg(host="127.0.0.1", port=5433, user="postgres", db="traffic"):
    env = dict(os.environ, PGPASSWORD=os.environ.get("PGPASSWORD", "pg-test-2026"),
               PGOPTIONS="-c statement_timeout=5000")
    lats = []
    for _ in range(10):
        t0 = time.perf_counter()
        rc, so, se = sh(["psql", "-h", host, "-p", str(port), "-U", user, "-d", db,
                         "-At", "-c", "SELECT 1"], timeout=10, env=env)
        lats.append((time.perf_counter() - t0) * 1000)
        if rc != 0:
            return {"ok": False, "error": se[:200]}
    return {"ok": True,
            "select1_rtt_ms_avg": round(statistics.mean(lats), 2),
            "select1_rtt_ms_p99": round(sorted(lats)[int(len(lats) * 0.99)], 2)}


# ---------- main ----------

def main():
    ap = argparse.ArgumentParser(description="沙箱硬件/cgroup/IO 基准 v2")
    ap.add_argument("--out-dir", default="/workspace/sandbox-baseline-v2")
    ap.add_argument("--io-dir", default="/workspace/.local/sandbox_io_v2")
    ap.add_argument("--io-size-gb", type=int, default=2)
    ap.add_argument("--runtime", type=int, default=10)
    ap.add_argument("--rounds", type=int, default=2)
    ap.add_argument("--cpu-sec", type=int, default=5)
    ap.add_argument("--direct", dest="direct", action="store_true", default=True)
    ap.add_argument("--no-direct", dest="direct", action="store_false")
    ap.add_argument("--pg-check", action="store_true", default=False)  # 默认关
    ap.add_argument("--skip-io", action="store_true", default=False)
    ap.add_argument("--skip-cpu", action="store_true", default=False)
    args = ap.parse_args()

    os.makedirs(args.out_dir, exist_ok=True)
    env = collect_environment(args.io_dir)
    mem_max = memory_max_bytes() or 8 * 1024**3
    mem_cur = int(read_text("/sys/fs/cgroup/memory.current", "0") or 0)
    safe_mem_mb = max(128, int((mem_max - mem_cur) / 1024**2 / 4))

    before = snapshot_counters()
    t_start = time.time()

    cpu = {}
    if not args.skip_cpu:
        quota = int(round(env.get("cgroup_effective_cpu_cores") or 4))
        cpu["single_thread"] = bench_cpu(1, args.cpu_sec)
        cpu["multi_thread"] = bench_cpu(max(2, quota), args.cpu_sec)

    mem = bench_memory(safe_mem_mb)

    if args.skip_io:
        disk = {"skipped": True}
    elif env.get("fio_path"):
        disk = bench_disk_fio(env["fio_path"], args.io_dir,
                              args.io_size_gb, args.runtime, args.rounds, args.direct)
    else:
        disk = bench_disk_fallback(args.io_dir, size_mb=512)

    pg = probe_pg() if args.pg_check else None

    after = snapshot_counters()
    wall = time.time() - t_start

    result = {
        "schema_version": SCHEMA_VERSION,
        "collected_at": time.strftime("%Y-%m-%d %H:%M:%S %z"),
        "wall_s": round(wall, 1),
        "environment": env,
        "loadavg_at_end": read_text("/proc/loadavg"),
        "cpu": cpu,
        "memory": mem,
        "disk_io": disk,
        "postgres": pg,
        "pressure_during_all_benches": diff_counters(before, after, wall),
        "notes": [
            "宿主 os.cpu_count / MemTotal 为宿主视图；实际配额看 cgroup_effective_cpu_cores / cgroup_memory_max_gib",
            "IO 结果里 qd1 = 低并发单次基线，qd32x4 = 高并发吞吐；两者都要看，否则无法区分介质抖动 vs 队列堆积",
            "任何单轮数字不可作为 SLA；rounds>=2 时结果含 median 与 min/max",
            "若 boot_id / lscpu_model 与上次不同，说明沙箱已迁移，前后数据不可直接对比",
            "fio 不可用时 fallback 只测低并发，high_qd=None 表示未测",
        ],
    }

    ts = time.strftime("%Y%m%d_%H%M%S")
    p_json = os.path.join(args.out_dir, f"sandbox_perf_baseline_{ts}.json")
    json.dump(result, open(p_json, "w"), ensure_ascii=False, indent=2)
    json.dump(result, open(os.path.join(args.out_dir, "sandbox_perf_baseline_latest.json"), "w"),
              ensure_ascii=False, indent=2)

    # MD 摘要
    def fmt(v, nd=2):
        return f"{v:.{nd}f}" if isinstance(v, float) else str(v)

    lines = [f"# 沙箱基准 v2 — {result['collected_at']}", ""]
    lines += ["## 环境",
              f"- boot_id: `{env['boot_id']}`",
              f"- CPU: {env['lscpu_model']}（宿主 {env['nproc_cmd']} 核），**cgroup 配额 {env['cgroup_effective_cpu_cores']} 核**",
              f"- 内存: 宿主 {env['host_mem_total_kb']} kB，**cgroup 上限 {env['cgroup_memory_max_gib']} GiB**",
              f"- IO 目标: dev={env.get('disk_target_dev')} fs={env.get('disk_fs_type')} "
              f"upperdir={env.get('overlay_upperdir')} 可用={env.get('disk_fs_free_gib')} GiB",
              f"- /dev/shm: {env.get('dev_shm_gib')} GiB；Docker 容器: {env.get('docker_containers')}",
              f"- fio: {env.get('fio_path')}（{env.get('fio_version')}）", ""]
    if cpu:
        lines += ["## CPU",
                  f"- 单线程: {cpu['single_thread']['ops_per_s_total']:,} ops/s",
                  f"- {cpu['multi_thread']['workers']} 线程: {cpu['multi_thread']['ops_per_s_total']:,} ops/s"
                  f"（实测占用 {cpu['multi_thread']['cpu_during']['cpu_cores_avg']} 核，"
                  f"限流 {cpu['multi_thread']['cpu_during']['cpu_nr_throttled_delta']} 次）", ""]
    lines += ["## 内存",
              f"- memcpy: {mem.get('memcpy_gib_s')} GiB/s（工作集 {mem.get('total_working_set_mb')} MB）", ""]
    if isinstance(disk, dict) and "cases" in disk:
        lines += ["## 磁盘 IO（fio，direct=%s，rounds=%d，每轮 %ds）" % (disk["direct"], disk["rounds"], disk["runtime_s"]), ""]
        lines += ["| case | 关键指标 | p99.9 ms | p99.99 ms |", "|---|---|---|---|"]
        for key, v in disk["cases"].items():
            if "error" in v:
                lines.append(f"| {key} | ERROR | — | — |"); continue
            if "read" in v and "write" in v:
                r, w = v["read"], v["write"]
                lines.append(f"| {key} | 读 {fmt(r['iops'],0)} / 写 {fmt(w['iops'],0)} IOPS | "
                             f"读 {r['clat_ms_p999']} / 写 {w['clat_ms_p999']} | "
                             f"读 {r['clat_ms_p9999']} / 写 {w['clat_ms_p9999']} |")
            else:
                lines.append(f"| {key} | {fmt(v['iops'],0)} IOPS / {v['bw_mib_s']} MiB/s | "
                             f"{v['clat_ms_p999']} | {v['clat_ms_p9999']} |")
        lines.append("")
    elif isinstance(disk, dict):
        lines += ["## 磁盘 IO（fallback）", f"```json\n{json.dumps(disk, indent=2, ensure_ascii=False)}\n```", ""]
    p_all = result["pressure_during_all_benches"]
    lines += ["## 基准期压力",
              f"- cpu_cores_avg={p_all['cpu_cores_avg']}, throttled={p_all['cpu_nr_throttled_delta']} 次",
              f"- mem_events_max_delta={p_all['mem_events_max_delta']}, oom_kill_delta={p_all['mem_events_oom_kill_delta']}",
              f"- psi_io_total_delta={p_all.get('psi_io_total_delta')}, psi_cpu_total_delta={p_all.get('psi_cpu_total_delta')}", ""]
    lines += [f"JSON: `{p_json}`"]

    md = "\n".join(lines)
    open(os.path.join(args.out_dir, "sandbox_perf_baseline_latest.md"), "w").write(md)
    print(md)


if __name__ == "__main__":
    main()

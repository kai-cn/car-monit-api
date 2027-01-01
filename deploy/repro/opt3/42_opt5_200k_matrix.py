#!/usr/bin/env python3
"""42_opt5_200k_matrix.py — 硬化稳定环境下的 20 万轨迹 produce 吞吐星型单因子优化矩阵。

口径对齐 Run 16（模拟器 rate=5000, duration=300, trips=200000, seed=20261260, time-scale=600, drain=90；
Flink 默认 ckpt=60s, batch=4000, flush=3000, chunk=500, trail_chunk=500, lookup_days=0, debounce=0, outbox=false, predelete=false, parallelism=4）。
内存安全硬化（吸取 2027-01-01 三次虚机重启教训，全部轮次恒定）：
  PG sb=256MB（硬限额 1.5G）、Flink heap=2048m（metaspace 固定 512m）、模拟器 heap=384m、四容器 --memory 硬上限 + restart=always。
数据基线：50M 造数三张 legacy 表已按用户授权 DROP，每轮 26 清理后断言 ODS=0 与 trail<1000。

契约：
- 完成且通过完整性校验才写 MARK/<tag>.done；失败不写 done，最多尝试 2 次后继续下一变体，绝不死循环。
- supervisor autostart=true 在沙箱重启后自动拉起本脚本，跳过 .done 变体，重跑未完成变体（幂等清理）。
"""
import json
import os
import signal
import subprocess
import sys
import time
import threading
import shutil
import fcntl

ROOT = '/workspace/car-monit-api'
OUT = f'{ROOT}/docs/flink/evidence/20270101-opt5-stable-200k'
ELOG = f'{OUT}/logs'
MARK = '/workspace/.local/opt5_stable_200k'
os.makedirs(ELOG, exist_ok=True)
os.makedirs(MARK, exist_ok=True)

ENV = dict(os.environ, PGPASSWORD='pg-test-2026', TZ='Asia/Shanghai')
LOCK_FH = open(f'{MARK}/matrix.lock', 'w')
try:
    fcntl.flock(LOCK_FH, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    print('another matrix instance running, exit', flush=True)
    sys.exit(0)

PG_BASE_ARGS = [
    '-c', 'shared_preload_libraries=pg_stat_statements',
    '-c', 'work_mem=8MB', '-c', 'maintenance_work_mem=256MB', '-c', 'effective_cache_size=3GB',
    '-c', 'max_wal_size=2GB', '-c', 'min_wal_size=256MB',
    '-c', 'checkpoint_timeout=10min', '-c', 'checkpoint_completion_target=0.9',
    '-c', 'wal_buffers=32MB', '-c', 'wal_compression=pglz',
    '-c', 'wal_level=logical', '-c', 'max_wal_senders=10', '-c', 'max_replication_slots=10',
    '-c', 'max_slot_wal_keep_size=2GB',
    '-c', 'max_parallel_maintenance_workers=2', '-c', 'max_parallel_workers_per_gather=0',
    '-c', 'max_worker_processes=8', '-c', 'max_parallel_workers=8',
    '-c', 'random_page_cost=1.1', '-c', 'effective_io_concurrency=200',
    '-c', 'synchronous_commit=off', '-c', 'max_connections=40', '-c', 'max_locks_per_transaction=128',
    '-c', 'autovacuum_vacuum_scale_factor=0.05', '-c', 'autovacuum_analyze_scale_factor=0.05',
    '-c', 'autovacuum_vacuum_cost_delay=10ms', '-c', 'autovacuum_vacuum_cost_limit=1000',
    '-c', 'autovacuum=on', '-c', 'autovacuum_max_workers=2', '-c', 'autovacuum_naptime=30s',
    '-c', 'full_page_writes=off',
]

BASE_FLINK = dict(
    checkpoint_ms='60000', batch_size='4000', flush_ms='3000',
    chunk_rows='500', trail_chunk='500', lookup_days='0', debounce='0',
    heap='2048m', metaspace='512m', metaspace_max='512m', comp_class_max='512m', parallelism='4',
)

VARIANTS = [
    ('B0_baseline_memsafe', '安全内存基线（Run16 计算与 sink 参数不变；PG sb=256MB, Flink heap=2048m, ckpt=60s, flush=3000, debounce=0）',
     dict(BASE_FLINK)),
    ('B1_ckpt300s', '相对 B0 仅改 checkpoint 间隔 60s -> 300s',
     dict(BASE_FLINK, checkpoint_ms='300000')),
    ('B2_flush1s', '相对 B0 仅改 JDBC flush 间隔 3000ms -> 1000ms',
     dict(BASE_FLINK, flush_ms='1000')),
    ('B3_bigbatch', '相对 B0 仅改批次大小：jdbc.batch.size 4000->8000, native chunk 500->1000, trail sql chunk 500->1000',
     dict(BASE_FLINK, batch_size='8000', chunk_rows='1000', trail_chunk='1000')),
    ('B4_debounce10s', '相对 B0 仅加闭合防抖：trail.close.debounce.ms 0 -> 10000',
     dict(BASE_FLINK, debounce='10000')),
]


def boot_id():
    try:
        return open('/proc/sys/kernel/random/boot_id').read().strip()
    except Exception:
        return 'unknown'


def log(msg):
    line = f'{time.strftime("%Y-%m-%d %H:%M:%S")} [opt5] {msg}'
    print(line, flush=True)
    with open(f'{OUT}/matrix.log', 'a', encoding='utf-8') as f:
        f.write(line + '\n')


def sh(cmd, timeout=600, env=None, log_file=None):
    e = dict(ENV, **(env or {}))
    if log_file:
        with open(log_file, 'a') as lf:
            lf.write(f'$ {cmd if isinstance(cmd, str) else " ".join(cmd)}\n')
            lf.flush()
            return subprocess.run(cmd, cwd=ROOT, env=e, stdout=lf, stderr=subprocess.STDOUT, timeout=timeout,
                                  shell=isinstance(cmd, str))
    return subprocess.run(cmd, cwd=ROOT, env=e, capture_output=True, text=True, timeout=timeout,
                          shell=isinstance(cmd, str))


def psql(sql, timeout=60, retries=5):
    last = ''
    for _ in range(retries):
        try:
            r = subprocess.run(['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic', '-At', '-c', sql],
                               env=ENV, capture_output=True, text=True, timeout=timeout)
            if r.returncode == 0:
                return r.stdout.strip()
            last = r.stderr[-200:]
        except Exception as e:
            last = str(e)
        time.sleep(3)
    raise RuntimeError(f'psql failed: {sql[:120]} err={last}')


def mem_events():
    d = {}
    for ln in open('/sys/fs/cgroup/memory.events'):
        k, v = ln.split()
        d[k] = int(v)
    return d


def current_sb_mb():
    return int(psql("SELECT (setting::int * 8192 / 1048576) FROM pg_settings WHERE name='shared_buffers'"))


def current_sb_mb_safe():
    try:
        return current_sb_mb()
    except Exception:
        return -1


def pg_run_cmd(sb_mb):
    return ['docker', 'run', '-d', '--name', 'cmt-pg18', '--restart=always', '--memory=1536m', '--memory-swap=1536m',
            '-e', 'POSTGRES_PASSWORD=pg-test-2026', '-e', 'POSTGRES_DB=traffic', '-e', 'TZ=Asia/Shanghai',
            '-v', '/workspace/pgdata:/var/lib/postgresql', '-p', '5433:5432', '--shm-size=256m',
            'postgres:18', 'postgres'] + ['-c', f'shared_buffers={sb_mb}MB'] + PG_BASE_ARGS


def clean_inactive_slots_and_checkpoint():
    """压测前清掉所有非活跃逻辑复制槽并做一次 CHECKPOINT，杜绝 WAL 被槽位钉死无法回收。"""
    slots = psql('SELECT slot_name FROM pg_replication_slots WHERE active=false').splitlines()
    for s in [x for x in slots if x.strip()]:
        psql(f"SELECT pg_drop_replication_slot('{s.strip()}')")
        log(f'清理非活跃逻辑复制槽 {s.strip()}')
    psql('CHECKPOINT;', timeout=120)


def ensure_containers_and_pg(sb_mb):
    for c in ('cmt-kafka', 'redis-single', 'cmt-es'):
        sh(['docker', 'start', c], timeout=60)
    sh(['docker', 'start', 'cmt-pg18'], timeout=60)
    for i in range(90):
        if sh(['docker', 'exec', 'cmt-pg18', 'pg_isready', '-U', 'postgres', '-d', 'traffic'], timeout=20).returncode == 0:
            break
        time.sleep(2)
    cur = current_sb_mb_safe()
    if cur != sb_mb:
        log(f'PG 当前 shared_buffers={cur}MB != 目标 {sb_mb}MB，优雅重建 PG 容器（数据卷 /workspace/pgdata 不变）')
        sh(['docker', 'stop', '-t', '30', 'cmt-pg18'], timeout=60)
        sh(['docker', 'rm', '-f', 'cmt-pg18'], timeout=60)
        cmd = pg_run_cmd(sb_mb)
        r = sh(cmd, timeout=60)
        if r.returncode != 0:
            raise RuntimeError('docker run PG 失败: ' + r.stderr[-200:])
        for i in range(90):
            if sh(['docker', 'exec', 'cmt-pg18', 'pg_isready', '-U', 'postgres', '-d', 'traffic'], timeout=20).returncode == 0:
                log(f'PG 就绪（目标 shared_buffers={sb_mb}MB，校验={current_sb_mb()}MB）')
                break
            time.sleep(1)
        else:
            raise RuntimeError('PG 重建后 90s 未就绪')
        time.sleep(3)
    else:
        log(f'PG shared_buffers={cur}MB 已匹配目标，无需重建')


def _is_flink_java(args):
    return bool(args) and os.path.basename(args[0]) == b'java' and b'job' in args[1:] and any(b'flink-trail-tools-1.0.0.jar' in a for a in args)


def _is_sim_java(args):
    return bool(args) and os.path.basename(args[0]) == b'java' and b'--mode=produce' in args and any(b'flink-trail-simulator-1.0.0.jar' in a for a in args)


def _proc_list():
    res = []
    me, pp = os.getpid(), os.getppid()
    for p in os.listdir('/proc'):
        if not p.isdigit() or int(p) in (1, me, pp):
            continue
        try:
            a = open(f'/proc/{p}/cmdline', 'rb').read().split(b'\0')
            if a and a[0]:
                res.append((int(p), a))
        except Exception:
            pass
    return res


def kill_flink_and_producer():
    targets = [pid for pid, a in _proc_list() if _is_flink_java(a) or _is_sim_java(a)]
    for pid in targets:
        try:
            os.kill(pid, signal.SIGTERM)
        except Exception:
            pass
    if targets:
        deadline = time.time() + 15
        while time.time() < deadline:
            if not [pid for pid in targets if os.path.exists(f'/proc/{pid}')]:
                break
            time.sleep(1)
        for pid in targets:
            try:
                os.kill(pid, signal.SIGKILL)
            except Exception:
                pass
        time.sleep(2)


def flink_pid():
    p = [pid for pid, a in _proc_list() if _is_flink_java(a)]
    return p[0] if p else None


def ensure_topic_4p():
    kt = ['/opt/kafka/bin/kafka-topics.sh', '--bootstrap-server', '127.0.0.1:9092']
    for _ in range(12):
        d = sh(['docker', 'exec', 'cmt-kafka'] + kt + ['--describe', '--topic', 'device-raw-data'], timeout=40)
        if d.returncode == 0 and 'PartitionCount: 4' in d.stdout:
            log('topic device-raw-data 已确认 4 分区')
            return True
        sh(['docker', 'exec', 'cmt-kafka'] + kt + ['--delete', '--topic', 'device-raw-data'], timeout=40)
        time.sleep(4)
        c = sh(['docker', 'exec', 'cmt-kafka'] + kt + ['--create', '--topic', 'device-raw-data', '--partitions', '4', '--replication-factor', '1'], timeout=40)
        if c.returncode == 0 or 'already exists' in (c.stdout + c.stderr):
            time.sleep(3)
    raise RuntimeError('topic 4 分区确认失败')


def clean_env(tag):
    kill_flink_and_producer()
    assert flink_pid() is None, 'Flink 未死透'
    clean_inactive_slots_and_checkpoint()
    r26 = sh(['bash', f'{ROOT}/deploy/repro/opt3/26_clean_bench_env.sh'], timeout=900,
             log_file=f'{ELOG}/clean_{tag}.log')
    if r26.returncode != 0:
        raise RuntimeError(f'26 清理 rc={r26.returncode}')
    ensure_topic_4p()
    cnt = psql('SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode')
    tcount = int(psql('SELECT count(*) FROM jl_data01.zdata_trail_fitting'))
    if cnt != '0' or tcount >= 1000:
        raise RuntimeError(f'清理后基线异常: ODS={cnt}, trail={tcount}')
    log(f'清理完成（ODS snapshot=0, trail={tcount}, topic=4p）')


def start_flink(tag, cfg, attempt):
    kill_flink_and_producer()
    group = f'flink-trail-opt5-{tag}-a{attempt}'
    env = dict(
        RECREATE_PG='0', MODE='bench', GROUP_ID=group, STARTUP_MODE='latest', RESTORE_SAVEPOINT='',
        CHECKPOINT_MS=cfg['checkpoint_ms'], BATCH_SIZE=cfg['batch_size'], FLUSH_MS=cfg['flush_ms'],
        CHUNK_ROWS=cfg['chunk_rows'], TRAIL_CHUNK=cfg['trail_chunk'], LOOKUP_WINDOW_DAYS=cfg['lookup_days'],
        CLOSE_DEBOUNCE_OVERRIDE=cfg['debounce'], OUTBOX_ENABLED_OVERRIDE='false', PREDELETE_OVERRIDE='false',
        FLINK_HEAP=cfg['heap'], METASPACE_SIZE=cfg['metaspace'], METASPACE_MAX=cfg['metaspace_max'],
        COMP_CLASS_MAX=cfg['comp_class_max'], PARALLELISM=cfg['parallelism'],
    )
    flog = f'{ELOG}/flink_{tag}_a{attempt}.log'
    lf = open(flog, 'w')
    lf.write(f'# env: {json.dumps(env, ensure_ascii=False)}\n')
    lf.flush()
    subprocess.Popen(['bash', f'{ROOT}/deploy/repro/opt3/02_start_stack.sh'],
                     env=dict(ENV, **env), stdout=lf, stderr=subprocess.STDOUT, start_new_session=True)
    for _ in range(75):
        time.sleep(2)
        fp = flink_pid()
        if not fp:
            continue
        txt = open(flog, errors='ignore').read()
        job_cfg_lines = [ln.split('JobCli - 配置 ', 1)[1].strip() for ln in txt.splitlines() if 'JobCli - 配置 ' in ln]
        if ' switched from state CREATED to RUNNING' in txt and len(job_cfg_lines) >= 40:
            time.sleep(5)
            fp2 = flink_pid()
            if not fp2:
                raise RuntimeError('Flink RUNNING 后进程退出')
            cmdline = open(f'/proc/{fp2}/cmdline', 'rb').read().replace(b'\0', b' ').decode('utf-8', 'replace')
            open(f'{OUT}/flink_cmd_{tag}.txt', 'w').write(cmdline + '\n')
            eff = {}
            for ln in job_cfg_lines:
                if ' = ' in ln:
                    k, v = ln.split(' = ', 1)
                    eff[k] = '******' if 'password' in k else v
            json.dump({'tag': tag, 'pid': fp2, 'group': group, 'env_passed_to_02': env,
                       'jobcli_effective_config': eff, 'jobcli_config_lines_count': len(job_cfg_lines)},
                      open(f'{OUT}/flink_config_{tag}.json', 'w'), ensure_ascii=False, indent=2)
            log(f'{tag} Flink RUNNING 就绪 pid={fp2} group={group} ckpt={cfg["checkpoint_ms"]} heap={cfg["heap"]}')
            return group
    raise RuntimeError('Flink 启动 RUNNING 超时')


def wal_lsn():
    return float(psql("SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), '0/0');"))


def compute_metrics(d, wal_bytes, patch_rows, version_dist, flink_log_path, mem_ev0, mem_ev1):
    t_prod = d.get('produce_done_s') or 0
    t_e2e = d.get('catchup_done_s') or 0
    base_trail = d.get('baseline', {}).get('trail_rows') or 0
    final_trail = int(psql('SELECT count(*) FROM jl_data01.zdata_trail_fitting'))
    trail_net = final_trail - base_trail
    ods_delta = d.get('final', {}).get('ods_exact_delta') or 0
    anc_final = d.get('final', {}).get('anchors_delta') or 0
    rates = []
    ss = d.get('samples') or []
    for a, b in zip(ss, ss[1:]):
        dt = b['t_s'] - a['t_s']
        if dt > 0 and a['t_s'] >= t_prod and dt < 30:
            rates.append((b['ods_ins_delta'] - a['ods_ins_delta']) / dt)
    rates_sorted = sorted(rates)
    med_rate = rates_sorted[len(rates_sorted) // 2] if rates_sorted else 0
    max_rate = max(rates) if rates else 0
    t995 = t_e2e
    for s in ss:
        if s['anchors_delta'] >= 0.995 * anc_final and anc_final > 0:
            t995 = s['t_s']
            break
    cs = [s for s in ss if s['t_s'] >= t_prod]
    catchup_pure = 0.0
    catchup_to_t995_pure = 0.0
    if len(cs) >= 2 and cs[-1]['t_s'] > cs[0]['t_s']:
        catchup_pure = round((cs[-1]['anchors_delta'] - cs[0]['anchors_delta']) / (cs[-1]['t_s'] - cs[0]['t_s']), 1)
    cs995 = [s for s in cs if s['t_s'] <= t995]
    if len(cs995) >= 2 and cs995[-1]['t_s'] > cs995[0]['t_s']:
        catchup_to_t995_pure = round((cs995[-1]['anchors_delta'] - cs995[0]['anchors_delta']) / (cs995[-1]['t_s'] - cs995[0]['t_s']), 1)
    flog = open(flink_log_path, errors='ignore').read()
    restarts = flog.count('switched from state RUNNING to RESTARTING')
    hb_timeouts = flog.count('Heartbeat of TaskManager with id') + flog.count('The heartbeat of ResourceManager with id')
    cpu_cores = 0.0
    throttled_delta = 0
    if len(ss) >= 2 and ss[-1]['t_s'] > ss[0]['t_s']:
        cpu_cores = round((ss[-1].get('cpu_usage_usec', 0) - ss[0].get('cpu_usage_usec', 0)) / ((ss[-1]['t_s'] - ss[0]['t_s']) * 1e6), 3)
        throttled_delta = ss[-1].get('cpu_throttled_usec', 0) - ss[0].get('cpu_throttled_usec', 0)
    return {
        'produce_done_s': t_prod, 'catchup_done_s': t_e2e, 'anchor_99_5pct_s': t995,
        'base_trail_rows': base_trail, 'final_trail_rows': final_trail, 'trail_net_delta': trail_net,
        'anchors_delta': anc_final, 'ods_exact_delta': ods_delta,
        'e2e_trails_per_s': round(trail_net / t_e2e, 1) if t_e2e else 0,
        'e2e_trails_per_s_by_t995': round(trail_net / t995, 1) if t995 else 0,
        'nominal_200k_trails_per_s_by_catchup': round(200000 / t_e2e, 1) if t_e2e else 0,
        'nominal_200k_trails_per_s_by_t995': round(200000 / t995, 1) if t995 else 0,
        'e2e_ods_rows_per_s': round(ods_delta / t_e2e, 1) if t_e2e else 0,
        'catchup_ods_median_per_s': round(med_rate), 'catchup_ods_max_per_s': round(max_rate),
        'catchup_pure_trails_per_s': catchup_pure,
        'catchup_to_t995_pure_trails_per_s': catchup_to_t995_pure,
        'patch_rows': patch_rows, 'version_dist': version_dist, 'wal_mb': round(wal_bytes / (1024 * 1024), 2),
        'max_cgroup_gb': max((s.get('cgroup_gb', 0) for s in ss), default=None),
        'max_flink_rss_mb': max((s.get('flink_rss_mb', 0) for s in ss), default=None),
        'cpu_cores_avg': cpu_cores, 'cpu_throttled_usec_delta': throttled_delta,
        'memory_events_max_delta': mem_ev1.get('max', 0) - mem_ev0.get('max', 0),
        'memory_events_oom_kill_delta': mem_ev1.get('oom_kill', 0) - mem_ev0.get('oom_kill', 0),
        'flink_restart_cnt': restarts, 'flink_hb_timeout_mentions': hb_timeouts,
    }


def run_one(tag, note, cfg, sb_mb=256):
    out_json = f'{ELOG}/{tag}_ab.json'
    marker = f'{MARK}/{tag}.done'
    if os.path.exists(marker):
        log(f'{tag} 已完成，跳过')
        return json.load(open(marker + '.json'))

    last_err = ''
    m = None
    for attempt in (1, 2):
        try:
            log(f'==== {tag} 第 {attempt} 次开始：{note} | sb={sb_mb}MB ====')
            kill_flink_and_producer()
            ensure_containers_and_pg(sb_mb)
            clean_env(tag)
            if os.path.exists(out_json):
                os.remove(out_json)
            wal0 = wal_lsn()
            mem_ev0 = mem_events()
            pg_settings = psql("SELECT name||'='||setting FROM pg_settings WHERE source<>'default' ORDER BY name;")
            open(f'{OUT}/pg_settings_{tag}.txt', 'w').write(pg_settings + '\n')
            pg_inspect_cmd = json.loads(sh(['docker', 'inspect', 'cmt-pg18', '--format', '{{json .Config.Cmd}}']).stdout)
            open(f'{OUT}/pg_docker_cmd_{tag}.json', 'w').write(json.dumps(pg_inspect_cmd, ensure_ascii=False))

            group = start_flink(tag, cfg, attempt)
            env = dict(P_RATE='5000', P_TRIPS='200000', P_DURATION='300', P_DRAIN_S='90',
                       P_SEED='20261260', P_GROUP=group, P_OUT=out_json,
                       P_SAMPLE_S='5', P_ODS_EVERY='0', P_KAFKA_EVERY='0', P_PROD_HEAP='384m',
                       P_CATCHUP_MAX_S='600', P_ANCHOR_FAST='0')
            manifest_path = f'{OUT}/service_manifest_{tag}.json'

            def snap_manifest():
                time.sleep(15)
                try:
                    sh(['python3', f'{ROOT}/deploy/repro/opt3/45_record_service_manifest.py',
                        '--profile', 'produce-bench', '--out', manifest_path], timeout=60)
                except Exception:
                    pass
            threading.Thread(target=snap_manifest, daemon=True).start()

            bench_out = f'{ELOG}/{tag}_bench.out'
            with open(bench_out, 'w') as lf:
                r = subprocess.run([sys.executable, '-u', f'{ROOT}/deploy/repro/opt3/25_produce_e2e_bench.py'],
                                   cwd=ROOT, env=dict(ENV, **env), stdout=lf, stderr=subprocess.STDOUT, timeout=1200)
            wal1 = wal_lsn()
            mem_ev1 = mem_events()
            if r.returncode != 0 or not os.path.exists(out_json):
                raise RuntimeError(f'25 号压测返回 rc={r.returncode}')
            d = json.load(open(out_json))
            try:
                patch_rows = int(float(psql('SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch') or 0))
                vrows = psql("SELECT version_no||':'||count(*) FROM jl_data01.zdata_trail_fitting GROUP BY version_no ORDER BY version_no").splitlines()
                version_dist = {ln.split(':')[0]: int(ln.split(':')[1]) for ln in vrows if ':' in ln}
            except Exception as stat_err:
                log(f'{tag} 收尾统计查询失败（不影响主指标）: {str(stat_err)[:160]}')
                patch_rows = 0
                version_dist = {}
            flog_path = f'{ELOG}/flink_{tag}_a{attempt}.log'
            m = compute_metrics(d, wal1 - wal0, patch_rows, version_dist, flog_path, mem_ev0, mem_ev1)
            m['full_commands'] = {
                'flink_java_cmd': open(f'{OUT}/flink_cmd_{tag}.txt').read().strip(),
                'simulator_java_cmd': (
                    '/usr/lib/jvm/java-21-openjdk-amd64/bin/java -XX:ActiveProcessorCount=4 -Xms256m -Xmx384m '
                    '-jar car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar '
                    '--mode=produce --bootstrap=127.0.0.1:9092 --topic=device-raw-data --rate=5000 --duration=300 --trips=200000 '
                    '--seed=20261260 --time-scale=600 --dup-rate=0 --late-rate=0 --vehicle-pool=300000 --max-active-trips=500000 '
                    '--tick-ms=5 --drain-seconds=90 --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic '
                    '--jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01'
                ),
                'pg_docker_cmd_json': pg_inspect_cmd,
            }
            m['producer_summary'] = d.get('produce_summary')
            if d.get('producer_rc') != 0 or (d.get('final', {}).get('anchors_delta') or 0) < 190000 \
                    or (d.get('final', {}).get('ods_exact_delta') or 0) < 2600000 or m['flink_restart_cnt'] > 0 \
                    or m['flink_hb_timeout_mentions'] > 0 or m['memory_events_oom_kill_delta'] > 0:
                raise RuntimeError(f'本轮数据无效: prod_rc={d.get("producer_rc")}, anc={m["anchors_delta"]}, '
                                   f'ods={m["ods_exact_delta"]}, restarts={m["flink_restart_cnt"]}, hb={m["flink_hb_timeout_mentions"]}, oom={m["memory_events_oom_kill_delta"]}')
            summary = {
                'tag': tag, 'note': note, 'attempt': attempt, 'ok': True, 'boot_id': boot_id(),
                'pg_shared_buffers_mb': sb_mb, 'flink_cfg': cfg,
                'metrics': m,
                'evidence': {
                    'ab_json': out_json, 'flink_cmd': f'flink_cmd_{tag}.txt',
                    'flink_config_json': f'flink_config_{tag}.json', 'pg_settings_file': f'pg_settings_{tag}.txt',
                    'producer_log': out_json.replace('.json', '.producer.log'), 'flink_log': flog_path,
                },
            }
            json.dump(summary, open(f'{OUT}/{tag}_summary.json', 'w'), ensure_ascii=False, indent=2)
            open(marker, 'w').write(time.strftime('%F %T'))
            json.dump(summary, open(marker + '.json', 'w'), ensure_ascii=False, indent=2)
            log(f'==== {tag} 完成: t995={m["anchor_99_5pct_s"]}s e2e={m["catchup_done_s"]}s prod={m["produce_done_s"]}s '
                f'trails/s(t995)={m["e2e_trails_per_s_by_t995"]} trails/s(e2e)={m["e2e_trails_per_s"]} '
                f'ods/s={m["e2e_ods_rows_per_s"]} 追平ODS中位/s={m["catchup_ods_median_per_s"]} patch={m["patch_rows"]} ====')
            kill_flink_and_producer()
            return summary
        except Exception as e:
            last_err = str(e)[:300]
            log(f'{tag} 第 {attempt} 次异常: {last_err}')
            try:
                if os.path.exists(out_json):
                    shutil.copy2(out_json, f'{ELOG}/{tag}_a{attempt}_ab.json')
                json.dump({'tag': tag, 'attempt': attempt, 'error': last_err, 'metrics': m, 'ts': time.strftime('%F %T')},
                          open(f'{ELOG}/{tag}_a{attempt}_error.json', 'w'), ensure_ascii=False, indent=2)
            except Exception as arch_err:
                log(f'{tag} 归档失败尝试证据异常: {arch_err}')
            kill_flink_and_producer()
            time.sleep(10)

    fail_obj = {'tag': tag, 'note': note, 'ok': False, 'failed': True, 'error': last_err, 'boot_id': boot_id()}
    json.dump(fail_obj, open(f'{OUT}/{tag}_summary.json', 'w'), ensure_ascii=False, indent=2)
    return fail_obj


def write_md_table(results):
    lines = [
        '| 轮次 | 说明 | t995(s) | e2e catchup(s) | producer(s) | trails/s (t995) | trails/s (e2e) | 追平纯trails/s(至t995) | ODS行/s(e2e) | 追平ODS中位/s | patch | max cgroup GB |',
        '|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|',
    ]
    for r in results:
        if not r.get('ok'):
            lines.append(f'| {r["tag"]} | 失败：{r.get("error", "")[:60]} | - | - | - | - | - | - | - | - | - | - |')
            continue
        m = r['metrics']
        lines.append(f'| {r["tag"]} | {r["note"][:36]} | {m["anchor_99_5pct_s"]} | {m["catchup_done_s"]} | {m["produce_done_s"]} '
                     f'| {m["e2e_trails_per_s_by_t995"]} | {m["e2e_trails_per_s"]} | {m["catchup_to_t995_pure_trails_per_s"]} | {m["e2e_ods_rows_per_s"]} '
                     f'| {m["catchup_ods_median_per_s"]} | {m["patch_rows"]} | {m["max_cgroup_gb"]} |')
    open(f'{OUT}/matrix_live_table.md', 'w').write('\n'.join(lines) + '\n')


def main():
    log(f'================ opt5 20 万轨迹硬化稳定环境星型单因子矩阵启动（sb=256MB 固定）boot_id={boot_id()} ================')
    results = []
    for tag, note, cfg in VARIANTS:
        res = run_one(tag, note, cfg, sb_mb=256)
        results.append(res)
        matrix = {
            'tested_at': time.strftime('%F %T%z'), 'boot_id': boot_id(),
            'strict_baseline_ref': 'Run 16 原始: t995=257.1s (783.1 trails/s), catchup_done_s=284.6s (707.4 trails/s), prod=158.6s, ods_rows/s=9903.2, catchup_ods_med=12239/s',
            'results': results,
        }
        json.dump(matrix, open(f'{OUT}/matrix_summary.json', 'w'), ensure_ascii=False, indent=2)
        write_md_table(results)
    open(f'{MARK}/matrix_complete.flag', 'w').write(time.strftime('%F %T'))
    log('全部变体执行完毕，矩阵结束。')


if __name__ == '__main__':
    main()

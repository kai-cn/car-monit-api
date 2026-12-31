#!/usr/bin/env python3
"""34_restore_prod_final.py — 50M 压测后恢复生产配置与全链路增量组件，并实测三端 HTTP 200。

支持分阶段执行（默认 all 串行执行全部）：
  pg        以 logical 参数重建 cmt-pg18（wal_level=logical / full_page_writes=on / max_wal_senders=10），
            幂等恢复 10 个为 10M 临时摘除的 ODS 索引 + opt3 幂等索引脚本，恢复逻辑复制槽与 publication。
  es        启动原 cmt-es 容器（不重建、不丢容器内数据），等待 yellow/green。
  kafka     确保 search-sync-v2-* 与 dlq topic 存在，将生产消费组位点重置到最新末端（避免重放旧事件复活已删孤儿文档）。
  sync      启动 SearchSyncJob（带 --jdbc-url 整行回查）、CDC（预建槽 + 全新 offset 文件，snapshot.mode=never）、OutboxRelay。
  apps      启动 API(9902) / Backend(9989) / Frontend(8080)，全程小堆防 8GiB cgroup OOM。
  verify    实测 captchaImage 直连、前端首页、/dev-api 代理 HTTP 200，核查 PG 参数/槽/进程/oom_kill，落 JSON。
  all       依次执行上述全部阶段。

注意：
  - 不修改 /etc/hosts；不重启 Flink 10M 实时作业（压测已结束，保留资源给生产三端与 ES 同步链路）。
  - 产物写入 $RESTORE_OUT_DIR（默认 docs/flink/evidence/20261231-opt3-10m-50m/prod-restore）。
"""
import argparse
import glob
import json
import os
import signal
import subprocess
import time
import urllib.error
import urllib.request

ROOT = '/workspace/car-monit-api'
FLINK_DIR = f'{ROOT}/car-monit-flink'
JAVA21 = '/usr/lib/jvm/java-21-openjdk-amd64/bin/java'
TOOLS_JAR = f'{FLINK_DIR}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar'
SYNC_JAR = f'{FLINK_DIR}/flink-trail-search-sync/target/flink-trail-search-sync-1.0.0.jar'
CDC_JAR = f'{FLINK_DIR}/flink-trail-cdc/target/flink-trail-cdc-1.0.0.jar'
API_JAR = f'{ROOT}/pro-business-api/target/pro-business-api-1.0.jar'
BACKEND_JAR = '/workspace/car-monit-backend/ruoyi-admin/target/ruoyi-admin.jar'
FRONT_ROOT = '/workspace/car-monit-front-new'

OUT_DIR = os.environ.get(
    'RESTORE_OUT_DIR',
    f'{ROOT}/docs/flink/evidence/20261231-opt3-10m-50m/prod-restore',
)
LOG_DIR = f'{OUT_DIR}/logs'
RUN_DIR = '/workspace/.local/prod-restore'
PID_DIR = f'{RUN_DIR}/pids'
for d in (OUT_DIR, LOG_DIR, RUN_DIR, PID_DIR):
    os.makedirs(d, exist_ok=True)

PG_ENV = dict(os.environ, PGPASSWORD='pg-test-2026')
PG_PSQL = ['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic', '-X', '-At']
PG_JDBC = 'jdbc:postgresql://127.0.0.1:5433/traffic'
SLOT = 'car_monit_search_sync_v2'
PUB = 'search_sync_v2_pub'
SYNC_GROUP = 'flink-search-sync-prod-final'
SEARCH_TOPICS = ['search-sync-v2-flow', 'search-sync-v2-fee', 'search-sync-v2-trail']
DLQ_TOPIC = 'search-sync-v2-dlq'
INTERNAL_TOKEN = 'cmt-internal-token-2026-opt2'


def log(msg):
    line = f"{time.strftime('%F %T')} {msg}"
    print(line, flush=True)
    with open(f'{LOG_DIR}/34-restore.log', 'a', encoding='utf-8') as f:
        f.write(line + '\n')


def oom_kill():
    with open('/sys/fs/cgroup/memory.events') as f:
        for line in f:
            if line.startswith('oom_kill '):
                return int(line.split()[1])
    return -1


def psql(sql, timeout=120, check=True):
    r = subprocess.run(PG_PSQL + ['-v', 'ON_ERROR_STOP=1', '-c', sql],
                       env=PG_ENV, capture_output=True, text=True, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError(f'psql failed rc={r.returncode}: {r.stderr[-800:]}\nSQL: {sql[:300]}')
    return r.stdout.strip()


def psql_file(path, timeout=1800):
    r = subprocess.run(['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic',
                        '-X', '-v', 'ON_ERROR_STOP=1', '-f', path],
                       env=PG_ENV, capture_output=True, text=True, timeout=timeout)
    if r.returncode != 0:
        raise RuntimeError(f'psql -f failed rc={r.returncode}: {r.stderr[-1200:]}')
    return r.stdout[-2000:] + r.stderr[-2000:]


def http_code(url, timeout=10, headers=None):
    req = urllib.request.Request(url, headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read(300)
            return r.status, body.decode('utf-8', 'replace')
    except urllib.error.HTTPError as e:
        return e.code, e.read(300).decode('utf-8', 'replace')
    except Exception as e:
        return -1, f'{type(e).__name__}: {e}'


def run_cmd(cmd, timeout=120, check=True):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError(f'cmd failed rc={r.returncode}: {" ".join(cmd)}\n{r.stderr[-800:]}\n{r.stdout[-800:]}')
    return r


def stop_matching(pattern):
    subprocess.run(['pkill', '-f', pattern], capture_output=True)


def start_proc(name, argv, env, cwd, log_name):
    log_path = f'{LOG_DIR}/{log_name}'
    lf = open(log_path, 'ab', buffering=0)
    p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=lf, stderr=subprocess.STDOUT,
                         env=env, cwd=cwd, start_new_session=True, close_fds=True)
    with open(f'{PID_DIR}/{name}.pid', 'w') as f:
        f.write(str(p.pid))
    log(f'start {name}: pid={p.pid}, log={log_path}')
    return p.pid


def pid_alive(name):
    pf = f'{PID_DIR}/{name}.pid'
    if not os.path.exists(pf):
        return False
    pid = int(open(pf).read().strip())
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


# ---------------------------------------------------------------- PG 阶段
def recreate_pg_logical():
    log('=== stage pg: 重建 cmt-pg18 为 logical + full_page_writes=on ===')
    for pat in ('flink-trail-tools-1.0.0.jar job', 'flink-trail-cdc-1.0.0.jar',
                'SearchSyncJob', 'pro-business-api-1.0.jar', 'ruoyi-admin.jar', 'vue-cli-service'):
        stop_matching(pat)
    time.sleep(4)

    # 若仍为 minimal（max_replication_slots=0），本机无可用槽需先处理
    run_cmd(['docker', 'rm', '-f', 'cmt-pg18'], check=False)
    docker_args = [
        'docker', 'run', '-d', '--name', 'cmt-pg18',
        '-e', 'POSTGRES_PASSWORD=pg-test-2026', '-e', 'POSTGRES_DB=traffic', '-e', 'TZ=Asia/Shanghai',
        '-v', '/workspace/pgdata:/var/lib/postgresql', '-p', '5433:5432', '--shm-size=256m',
        'postgres:18', 'postgres',
        '-c', 'shared_preload_libraries=pg_stat_statements',
        '-c', 'shared_buffers=1024MB', '-c', 'work_mem=16MB', '-c', 'maintenance_work_mem=512MB',
        '-c', 'effective_cache_size=4GB',
        '-c', 'max_wal_size=4GB', '-c', 'min_wal_size=512MB',
        '-c', 'checkpoint_timeout=30min', '-c', 'checkpoint_completion_target=0.9',
        '-c', 'wal_buffers=256MB', '-c', 'wal_compression=pglz',
        '-c', 'wal_level=logical', '-c', 'max_wal_senders=10', '-c', 'max_replication_slots=10',
        '-c', 'max_parallel_maintenance_workers=2', '-c', 'max_parallel_workers_per_gather=0',
        '-c', 'max_worker_processes=8', '-c', 'max_parallel_workers=8',
        '-c', 'random_page_cost=1.1', '-c', 'effective_io_concurrency=200', '-c', 'synchronous_commit=off',
        '-c', 'max_connections=100', '-c', 'max_locks_per_transaction=128',
        '-c', 'autovacuum=on', '-c', 'autovacuum_max_workers=2', '-c', 'autovacuum_naptime=30s',
        '-c', 'autovacuum_vacuum_scale_factor=0.05', '-c', 'autovacuum_analyze_scale_factor=0.05',
        '-c', 'full_page_writes=on',
    ]
    run_cmd(docker_args, timeout=60)
    deadline = time.time() + 300
    ready = False
    while time.time() < deadline:
        r = run_cmd(['docker', 'exec', 'cmt-pg18', 'pg_isready', '-U', 'postgres', '-d', 'traffic'], check=False)
        if r.returncode == 0 and psql('select 1', timeout=10, check=False) == '1':
            ready = True
            break
        time.sleep(3)
    if not ready:
        raise RuntimeError('PG logical 容器 300s 内未就绪')

    # 重启后如存在旧复制槽则清理非本目标槽
    slots = psql('SELECT slot_name FROM pg_replication_slots').splitlines()
    for s in slots:
        s = s.strip()
        if s and s != SLOT:
            psql(f"SELECT pg_drop_replication_slot('{s}')", check=False)
    psql('CHECKPOINT;')
    settings = {}
    for k in ('wal_level', 'full_page_writes', 'max_wal_senders', 'max_replication_slots', 'autovacuum'):
        settings[k] = psql(f'show {k}')
    log(f'PG 恢复参数: {settings}')
    expected = {'wal_level': 'logical', 'full_page_writes': 'on', 'max_wal_senders': '10', 'max_replication_slots': '10'}
    for k, v in expected.items():
        if settings.get(k) != v:
            raise RuntimeError(f'PG 参数未达预期 {k}={settings.get(k)} != {v}')

    restore_indexes()
    restore_slot_and_pub()
    with open(f'{OUT_DIR}/pg_restore_settings.json', 'w') as f:
        json.dump({'settings': settings, 'oom_kill': oom_kill()}, f, ensure_ascii=False, indent=2)


def restore_indexes():
    log('恢复 10 个 10M 临时摘除的 ODS 索引（IF NOT EXISTS 幂等）')
    src = '/workspace/.local/logs/rebuild-ods-indexes-for-10m.sql'
    sql_text = open(src, encoding='utf-8').read()
    stmts = [s.strip() for s in sql_text.split(';') if s.strip()]
    idx_results = []
    for st in stmts:
        st_if = st.replace('CREATE UNIQUE INDEX ', 'CREATE UNIQUE INDEX IF NOT EXISTS ', 1) \
            if st.startswith('CREATE UNIQUE INDEX ') else st.replace('CREATE INDEX ', 'CREATE INDEX IF NOT EXISTS ', 1)
        t0 = time.time()
        try:
            psql(st_if, timeout=1800)
            idx_results.append({'ok': True, 'elapsed_s': round(time.time() - t0, 2), 'ddl': st_if})
            log(f'  index ok ({time.time()-t0:.1f}s): {st_if[:95]}')
        except Exception as e:
            idx_results.append({'ok': False, 'error': str(e)[:500], 'ddl': st_if})
            log(f'  index FAIL: {e}')

    opt3_sql = f'{ROOT}/deploy/sql/opt3/03_opt3_perf_indexes.sql'
    opt3_out = ''
    if os.path.exists(opt3_sql):
        opt3_out = psql_file(opt3_sql, timeout=1800)
        log('opt3 幂等索引脚本执行完成')

    # 从语句中正则提取索引名与表名
    import re
    expected_names = []
    for st in stmts:
        m = re.search(r'CREATE\s+(?:UNIQUE\s+)?INDEX\s+(\S+)\s+ON\s+(\S+)', st, re.I)
        if m:
            expected_names.append((m.group(1), m.group(2).split('.')[-1]))
    existing = {}
    for name, tbl in expected_names:
        cnt = psql(f"SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace "
                   f"WHERE n.nspname='jl_data01' AND c.relkind='i' AND c.relname='{name}'")
        existing[name] = cnt == '1'

    out = {'rebuild_sql_results': idx_results, 'expected_index_exists': existing,
           'all_10_present': all(existing.values()), 'opt3_tail': opt3_out[-1000:]}
    with open(f'{OUT_DIR}/ods_indexes_restore.json', 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
    if not all(existing.values()) or not all(r['ok'] for r in idx_results):
        raise RuntimeError('部分 ODS 索引恢复失败，详见 ods_indexes_restore.json')


def restore_slot_and_pub():
    pubs = psql('SELECT pubname FROM pg_publication').splitlines()
    if PUB not in [p.strip() for p in pubs]:
        raise RuntimeError(f'publication {PUB} 不存在！现有: {pubs}')
    slots = [s.strip() for s in psql('SELECT slot_name FROM pg_replication_slots').splitlines() if s.strip()]
    if SLOT not in slots:
        psql(f"SELECT pg_create_logical_replication_slot('{SLOT}', 'pgoutput')")
        log(f'已创建逻辑复制槽 {SLOT}')
    info = psql(f"SELECT slot_name, active, plugin, slot_type FROM pg_replication_slots WHERE slot_name='{SLOT}'")
    log(f'复制槽状态: {info}')
    with open(f'{OUT_DIR}/slot_pub_restore.json', 'w') as f:
        json.dump({'slot_info': info, 'publications': pubs}, f, ensure_ascii=False, indent=2)


# ---------------------------------------------------------------- ES / Kafka 阶段
def start_es():
    log('=== stage es: 启动原 cmt-es 容器（保留容器内索引数据） ===')
    run_cmd(['docker', 'start', 'cmt-es'], timeout=120)
    ok = False
    last = None
    for _ in range(90):
        st, body = http_code('http://127.0.0.1:9200/_cluster/health', timeout=5)
        last = {'http': st, 'body': body[:300]}
        if st == 200:
            ok = True
            break
        time.sleep(3)
    if not ok:
        raise RuntimeError(f'ES 启动后健康检查失败: {last}')
    st_c, body_c = http_code('http://127.0.0.1:9200/_cat/indices/*v2*?h=index,docs.count,store.size&format=json', timeout=15)
    with open(f'{OUT_DIR}/es_restore_status.json', 'w') as f:
        json.dump({'cluster_health': last, 'v2_indices_http': st_c, 'v2_indices_raw': body_c[:3000]}, f, ensure_ascii=False, indent=2)
    log(f'ES 已就绪，v2 索引列表 HTTP={st_c}')


def kafka_bin(name):
    return f'/opt/kafka/bin/{name}'


def ensure_kafka():
    log('=== stage kafka: 确认 search-sync topic 并初始化消费组位点到最新 ===')
    def kexec(tool, args, timeout=60):
        return run_cmd(['docker', 'exec', 'cmt-kafka', kafka_bin(tool), *args], timeout=timeout, check=False)

    existing = kexec('kafka-topics.sh', ['--bootstrap-server', 'localhost:9092', '--list']).stdout.splitlines()
    existing = [x.strip() for x in existing if x.strip()]
    for t, parts in [(t, 4) for t in SEARCH_TOPICS] + [(DLQ_TOPIC, 1)]:
        if t not in existing:
            r = kexec('kafka-topics.sh', ['--bootstrap-server', 'localhost:9092', '--create',
                                          '--topic', t, '--partitions', str(parts), '--replication-factor', '1'])
            log(f'创建 topic {t}: rc={r.returncode} {r.stdout.strip()} {r.stderr.strip()[:200]}')

    # 新消费组先指到末端，避免 EARLIEST 重放历史 outbox/CDC 消息导致旧 payload 覆盖 ES 新文档
    group_init = []
    for t in SEARCH_TOPICS:
        r = kexec('kafka-consumer-groups.sh', [
            '--bootstrap-server', 'localhost:9092', '--group', SYNC_GROUP,
            '--topic', t, '--reset-offsets', '--to-latest', '--execute',
        ], timeout=90)
        group_init.append({'topic': t, 'rc': r.returncode, 'out': (r.stdout + r.stderr)[-800:]})
        log(f'消费组 {SYNC_GROUP} topic={t} reset-to-latest rc={r.returncode}')
    desc = kexec('kafka-consumer-groups.sh', ['--bootstrap-server', 'localhost:9092', '--group', SYNC_GROUP, '--describe'], timeout=60)
    with open(f'{OUT_DIR}/kafka_group_init.json', 'w', encoding='utf-8') as f:
        json.dump({'resets': group_init, 'describe_rc': desc.returncode, 'describe': desc.stdout + desc.stderr}, f, ensure_ascii=False, indent=2)


# ---------------------------------------------------------------- 增量同步进程阶段
def ensure_logback_xml():
    cfg = f"{RUN_DIR}/logback-cdc-info.xml"
    if not os.path.exists(cfg):
        with open(cfg, 'w', encoding='utf-8') as f:
            f.write("""<configuration>
  <appender name="STDOUT" class="ch.qos.logback.core.ConsoleAppender">
    <encoder><pattern>%d{HH:mm:ss.SSS} %-5level [%thread] %logger{36} - %msg%n</pattern></encoder>
  </appender>
  <logger name="org.apache.kafka" level="WARN"/>
  <logger name="io.debezium" level="INFO"/>
  <root level="INFO"><appender-ref ref="STDOUT"/></root>
</configuration>
""")
    return cfg


def start_sync_services():
    log('=== stage sync: 启动 SearchSync / CDC / OutboxRelay ===')
    for pat in ('flink-trail-cdc-1.0.0.jar', 'SearchSyncJob'):
        stop_matching(pat)
    time.sleep(3)

    # 1. SearchSyncJob（本地 MiniCluster 形态，带 PG 整行回查保证完整文档）
    sync_cp = f'{TOOLS_JAR}:{SYNC_JAR}'
    start_proc('search-sync', [
        JAVA21, '-XX:ActiveProcessorCount=2', '-Xms128m', '-Xmx640m', '-cp', sync_cp,
        'com.ruoyi.flink.sync.SearchSyncJob',
        '--bootstrap-servers', '127.0.0.1:9092',
        '--topics', ','.join(SEARCH_TOPICS),
        '--group', SYNC_GROUP,
        '--es', 'http://127.0.0.1:9200',
        '--dlq-topic', DLQ_TOPIC,
        '--jdbc-url', PG_JDBC,
        '--jdbc-user', 'postgres', '--jdbc-password', 'pg-test-2026',
        '--schema', 'jl_data01', '--checkpoint-ms', '30000', '--sink-parallelism', '2',
    ], dict(os.environ), ROOT, 'search-sync.log')
    time.sleep(20)

    # 2. CDC（预建槽 + 全新不存在的 offset 文件；snapshot.mode=never 在代码内固定）
    offset_file = f'{RUN_DIR}/cdc-offsets-{int(time.time())}.dat'
    if os.path.exists(offset_file):
        os.remove(offset_file)
    ensure_logback_xml()
    start_proc('cdc', [
        JAVA21, f'-Dlogback.configurationFile={RUN_DIR}/logback-cdc-info.xml',
        '-XX:ActiveProcessorCount=2', '-Xms64m', '-Xmx512m', '-jar', CDC_JAR,
        '--mode=cdc', '--bootstrap-servers=127.0.0.1:9092',
        f'--jdbc-url={PG_JDBC}', '--jdbc-user=postgres', '--jdbc-password=pg-test-2026',
        '--schema=jl_data01', f'--slot={SLOT}', f'--publication={PUB}',
        f'--offset-file={offset_file}', '--metrics-port=18081',
    ], dict(os.environ), ROOT, 'cdc.log')
    time.sleep(18)

    # 3. OutboxRelay
    start_proc('outbox', [
        JAVA21, '-XX:ActiveProcessorCount=1', '-Xms64m', '-Xmx256m', '-jar', CDC_JAR,
        '--mode=outbox', '--bootstrap-servers=127.0.0.1:9092',
        f'--jdbc-url={PG_JDBC}', '--jdbc-user=postgres', '--jdbc-password=pg-test-2026',
        '--schema=jl_data01', '--batch=200', '--metrics-port=18082',
    ], dict(os.environ), ROOT, 'outbox-relay.log')
    time.sleep(8)

    alive = {n: pid_alive(n) for n in ('search-sync', 'cdc', 'outbox')}
    slot_active = psql(f"SELECT active FROM pg_replication_slots WHERE slot_name='{SLOT}'")
    log(f'sync 进程存活={alive}, slot active={slot_active}, oom_kill={oom_kill()}')
    with open(f'{OUT_DIR}/sync_processes_status.json', 'w') as f:
        json.dump({'alive': alive, 'slot_active': slot_active, 'oom_kill': oom_kill()}, f, ensure_ascii=False, indent=2)
    if not all(alive.values()):
        raise RuntimeError(f'SearchSync/CDC/Outbox 存在未存活进程: {alive}，查日志 {LOG_DIR}')


# ---------------------------------------------------------------- 三端应用阶段
def start_api():
    stop_matching('pro-business-api-1.0.jar')
    time.sleep(3)
    env = dict(os.environ,
               SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_URL='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01&stringtype=unspecified&options=-c%20statement_timeout%3D30000',
               SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_USERNAME='postgres',
               SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_PASSWORD='pg-test-2026',
               TRAFFIC_INTERNAL_TOKEN=INTERNAL_TOKEN,
               SUSPICIOUS_SYNC_SECRET='cmt-suspicious-secret-2026-opt2',
               SYSBASE_URL='http://127.0.0.1:9989',
               TRAFFIC_AUTH_ENABLED='false',
               TRAFFIC_SYNC_ENABLED='false')
    start_proc('api', [JAVA21, '-Xms256m', '-Xmx640m', '-jar', API_JAR, '--server.port=9902'],
               env, ROOT, 'api-9902.log')


def start_backend():
    stop_matching('ruoyi-admin.jar')
    time.sleep(3)
    env = dict(os.environ,
               SPRING_DATASOURCE_DRUID_MASTER_URL='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=carmonit&stringtype=unspecified&ApplicationName=carmonit-backend',
               SPRING_DATASOURCE_DRUID_MASTER_USERNAME='postgres',
               SPRING_DATASOURCE_DRUID_MASTER_PASSWORD='pg-test-2026',
               REDIS_HOST='127.0.0.1', REDIS_PORT='6379',
               JWT_SECRET='cmt-jwt-secret-2026-opt2-0123456789abcdef',
               VEHICLE_MONITOR_BASE_URL='http://127.0.0.1:9902',
               TRAFFIC_INTERNAL_TOKEN=INTERNAL_TOKEN,
               SUSPICIOUS_SYNC_SECRET='cmt-suspicious-secret-2026-opt2',
               EXPORT_DOWNLOAD_SECRET='cmt-export-download-secret-2026-opt2-abcdef',
               RUOYI_PROFILE='/tmp/ruoyi-upload')
    start_proc('backend', [JAVA21, '-Xms256m', '-Xmx640m', '-jar', BACKEND_JAR, '--server.port=9989'],
               env, '/workspace/car-monit-backend', 'backend-9989.log')


def start_front():
    stop_matching('vue-cli-service')
    time.sleep(3)
    env = dict(os.environ,
               PATH='/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
               NODE_ENV='development', BROWSER='none',
               VUE_APP_PROXY_TARGET='http://127.0.0.1:9989',
               NODE_OPTIONS='--max-old-space-size=768 --openssl-legacy-provider')
    start_proc('front', ['/usr/bin/node', 'node_modules/@vue/cli-service/bin/vue-cli-service.js', 'serve', '--port', '8080'],
               env, FRONT_ROOT, 'front-8080.log')


def start_apps():
    log('=== stage apps: 启动 API 9902 / Backend 9989 / Front 8080 ===')
    # 先确保 Redis / Kafka 容器健康
    for c in ('redis-single', 'cmt-kafka'):
        run_cmd(['docker', 'start', c], check=False)
    def wait_http(name, url, hdr, max_s):
        t0 = time.time()
        code, body = -1, ''
        while time.time() - t0 < max_s:
            code, body = http_code(url, timeout=10, headers=hdr)
            if code == 200:
                break
            time.sleep(5)
        return {'url': url, 'http': code, 'elapsed_s': round(time.time() - t0, 1), 'body_head': body[:200]}

    # 分批错峰启动，避免 JVM 预热峰值与 webpack 编译峰值叠加触发 8GiB cgroup OOM
    results = {}
    start_api()
    results['api_internal'] = wait_http(
        'api_internal',
        'http://127.0.0.1:9902/api/v1/internal/base/snapshotflow/list?pageNum=1&pageSize=1&applyTime1=2025-11-30%2000:00:00&applyTime2=2025-11-30%2000:01:00',
        {'X-Internal-Token': INTERNAL_TOKEN}, 240)
    log(f"api_internal: http={results['api_internal']['http']} ({results['api_internal']['elapsed_s']}s)")
    time.sleep(10)

    start_backend()
    results['backend_captcha'] = wait_http('backend_captcha', 'http://127.0.0.1:9989/captchaImage', None, 240)
    log(f"backend_captcha: http={results['backend_captcha']['http']} ({results['backend_captcha']['elapsed_s']}s)")
    time.sleep(10)

    start_front()
    results['front_index'] = wait_http('front_index', 'http://127.0.0.1:8080/', None, 360)
    log(f"front_index: http={results['front_index']['http']} ({results['front_index']['elapsed_s']}s)")

    with open(f'{OUT_DIR}/apps_ready_status.json', 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=2)


def verify_all():
    log('=== stage verify: 生产参数、复制槽、同步进程、三端与代理实测 ===')
    settings = {k: psql(f'show {k}') for k in ('wal_level', 'full_page_writes', 'max_wal_senders', 'max_replication_slots')}
    slot_row = psql(f"SELECT slot_name || '|' || active || '|' || coalesce(confirmed_flush_lsn::text,'') FROM pg_replication_slots WHERE slot_name='{SLOT}'")
    processes = {n: pid_alive(n) for n in ('search-sync', 'cdc', 'outbox', 'api', 'backend', 'front')}
    http_checks = {}
    for key, url, hdr in [
        ('backend_captcha_9989', 'http://127.0.0.1:9989/captchaImage', None),
        ('front_root_8080', 'http://127.0.0.1:8080/', None),
        ('front_proxy_dev_api', 'http://127.0.0.1:8080/dev-api/captchaImage', None),
        ('api_9902_internal', 'http://127.0.0.1:9902/api/v1/internal/base/snapshotflow/list?pageNum=1&pageSize=1&applyTime1=2025-11-30%2000:00:00&applyTime2=2025-11-30%2000:01:00', {'X-Internal-Token': INTERNAL_TOKEN}),
    ]:
        codes = []
        sample = ''
        for _ in range(3):
            c, b = http_code(url, timeout=15, headers=hdr)
            codes.append(c)
            sample = b[:240]
            if c == 200:
                break
            time.sleep(2)
        http_checks[key] = {'url': url, 'codes': codes, 'ok': all(c == 200 for c in codes), 'sample': sample}

    st_es, _ = http_code('http://127.0.0.1:9200/_cluster/health', timeout=5)
    result = {
        'verified_at': time.strftime('%F %T%z'),
        'pg_settings': settings,
        'replication_slot': slot_row,
        'es_health_http': st_es,
        'processes_alive': processes,
        'http_checks': http_checks,
        'oom_kill': oom_kill(),
        'memory_current_bytes': int(open('/sys/fs/cgroup/memory.current').read().strip()),
    }
    result['all_ok'] = (
        settings == {'wal_level': 'logical', 'full_page_writes': 'on', 'max_wal_senders': '10', 'max_replication_slots': '10'}
        and '|true|' in slot_row
        and all(processes.values())
        and st_es == 200
        and http_checks['backend_captcha_9989']['ok']
        and http_checks['front_root_8080']['ok']
        and http_checks['front_proxy_dev_api']['ok']
        and http_checks['api_9902_internal']['ok']
        and result['oom_kill'] == 0
    )
    with open(f'{OUT_DIR}/34_restore_result.json', 'w', encoding='utf-8') as f:
        json.dump(result, f, ensure_ascii=False, indent=2)
    log('最终核验结果: ' + json.dumps({k: v for k, v in result.items() if k != 'http_checks'}, ensure_ascii=False))
    log('HTTP 实测: ' + json.dumps(http_checks, ensure_ascii=False))
    if not result['all_ok']:
        raise SystemExit(1)


STAGES = {
    'pg': recreate_pg_logical,
    'es': start_es,
    'kafka': ensure_kafka,
    'sync': start_sync_services,
    'apps': start_apps,
    'verify': verify_all,
}

if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--stage', default='all', choices=list(STAGES.keys()) + ['all'])
    args = ap.parse_args()
    order = ['pg', 'es', 'kafka', 'sync', 'apps', 'verify'] if args.stage == 'all' else [args.stage]
    for s in order:
        STAGES[s]()

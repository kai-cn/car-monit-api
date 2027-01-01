#!/usr/bin/env python3
"""45_record_service_manifest.py — 服务完整启动命令记录与一致性核验（service-startup-manifest/v1）。

规范要点：
- 容器服务以 `docker inspect` 为唯一事实源：记录真实 Config.Cmd / Env / Memory / RestartPolicy，同时附标准 docker run 模板。
- Java/Node 进程以 `/proc/<pid>/cmdline` 原始 argv 为唯一事实源，附 PID、cwd、RSS、完整命令行；禁止用脚本推断值冒充实际运行参数。
- 未运行的服务给出完整可复制启动命令，显式标 `running_now=false`、`recorded_source=template`。
- 带 `<...>` 占位符（如 group-id）的运行中实例以实测 argv 为准，方便复现时替换 group-id 即可重放。

用法：
  python3 45_record_service_manifest.py --out /path/service_manifest.json --profile produce-bench
"""
import argparse
import json
import os
import subprocess
import time

SCHEMA = 'service-startup-manifest/v1'
ROOT = '/workspace/car-monit-api'
J = '/usr/lib/jvm/java-21-openjdk-amd64/bin/java'
FLINK_DIR = f'{ROOT}/car-monit-flink'
TOOLS_JAR = f'{FLINK_DIR}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar'
SYNC_JAR = f'{FLINK_DIR}/flink-trail-search-sync/target/flink-trail-search-sync-1.0.0.jar'
SIM_JAR = f'{FLINK_DIR}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar'
CDC_JAR = f'{FLINK_DIR}/flink-trail-cdc/target/flink-trail-cdc-1.0.0.jar'
API_JAR = f'{ROOT}/pro-business-api/target/pro-business-api-1.0.jar'
BE_JAR = '/workspace/car-monit-backend/ruoyi-admin/target/ruoyi-admin.jar'
PGJ = 'jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01&reWriteBatchedInserts=true'
PGJ_PLAIN = 'jdbc:postgresql://127.0.0.1:5433/traffic'

PG_DOCKER_RUN_SAFE = (
    'docker run -d --name cmt-pg18 --restart=always --memory=1536m --memory-swap=1536m '
    '-e POSTGRES_PASSWORD=pg-test-2026 -e POSTGRES_DB=traffic -e TZ=Asia/Shanghai '
    '-v /workspace/pgdata:/var/lib/postgresql -p 5433:5432 --shm-size=256m postgres:18 postgres '
    '-c shared_preload_libraries=pg_stat_statements -c shared_buffers=256MB -c work_mem=8MB -c maintenance_work_mem=256MB '
    '-c effective_cache_size=3GB -c max_wal_size=2GB -c min_wal_size=256MB -c checkpoint_timeout=10min -c checkpoint_completion_target=0.9 '
    '-c wal_buffers=32MB -c wal_compression=pglz -c wal_level=logical -c max_wal_senders=10 -c max_replication_slots=10 '
    '-c max_slot_wal_keep_size=2GB -c max_parallel_maintenance_workers=2 -c max_parallel_workers_per_gather=0 '
    '-c max_worker_processes=8 -c max_parallel_workers=8 -c random_page_cost=1.1 -c effective_io_concurrency=200 '
    '-c synchronous_commit=off -c max_connections=40 -c max_locks_per_transaction=128 -c autovacuum=on '
    '-c autovacuum_max_workers=2 -c autovacuum_naptime=30s -c autovacuum_vacuum_scale_factor=0.05 '
    '-c autovacuum_analyze_scale_factor=0.05 -c full_page_writes=off'
)

KAFKA_ENV = {
    'KAFKA_ADVERTISED_LISTENERS': 'PLAINTEXT://127.0.0.1:9092',
    'KAFKA_INTER_BROKER_LISTENER_NAME': 'PLAINTEXT',
    'KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR': '1',
    'KAFKA_CONTROLLER_QUORUM_VOTERS': '1@127.0.0.1:9093',
    'KAFKA_LISTENERS': 'PLAINTEXT://127.0.0.1:9092,CONTROLLER://127.0.0.1:9093',
    'KAFKA_CONTROLLER_LISTENER_NAMES': 'CONTROLLER',
    'KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR': '1',
    'KAFKA_NODE_ID': '1',
    'KAFKA_LISTENER_SECURITY_PROTOCOL_MAP': 'CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT',
    'KAFKA_HEAP_OPTS': '-Xms256m -Xmx512m',
    'KAFKA_PROCESS_ROLES': 'broker,controller',
    'KAFKA_TRANSACTION_STATE_LOG_MIN_ISR': '1',
    'KAFKA_AUTO_CREATE_TOPICS_ENABLE': 'true',
    'KAFKA_LOG_DIRS': '/tmp/kraft-combined-logs',
    'KAFKA_LOG_RETENTION_MS': '10800000',
}
KAFKA_DOCKER_RUN = ('docker run -d --name cmt-kafka --restart=always --network host --memory=1073741824 --memory-swap=1073741824 '
                    + ' '.join(f"-e '{k}={v}'" for k, v in KAFKA_ENV.items()) + ' apache/kafka:3.9.1')
ES_DOCKER_RUN = ('docker run -d --name cmt-es --restart=always --network host --memory=805306368 --memory-swap=805306368 '
                 '-e discovery.type=single-node -e xpack.security.enabled=false -e xpack.ml.enabled=false '
                 '-e "ES_JAVA_OPTS=-Xms256m -Xmx256m" elasticsearch:7.17.28')
REDIS_DOCKER_RUN = ('docker run -d --name redis-single --restart=always --network host --memory=268435456 '
                    'redis:7 redis-server --appendonly no --maxmemory 128mb --maxmemory-policy allkeys-lru')


def flink_template(outbox='false'):
    return (
        f"{J} -XX:ActiveProcessorCount=4 -Dlogback.configurationFile=/workspace/.local/logback-info.xml "
        f"-Xms2048m -Xmx2048m -XX:MetaspaceSize=512m -XX:MaxMetaspaceSize=512m -XX:CompressedClassSpaceSize=512m "
        f"-XX:+UnlockExperimentalVMOptions -XX:G1NewSizePercent=30 -XX:G1MaxNewSizePercent=40 "
        f"-jar {TOOLS_JAR} job --kafka-bootstrap=127.0.0.1:9092 --kafka-topic=device-raw-data "
        f"--group-id=<GROUP_ID> --startup-mode=latest --restore-savepoint= --trail.lookup.entime.window.days=0 "
        f"--jdbc-url='{PGJ}' --jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01 "
        f"--parallelism=4 --checkpoint-dir=file:///workspace/.local/flink-ckpt --job.checkpoint.interval.ms=60000 "
        f"--redis.enabled=false --sink.outbox.enabled={outbox} --sink.raw.archive.enabled=false "
        f"--jdbc.batch.size=4000 --jdbc.flush.interval.ms=3000 --sink.raw.native-bulk.enabled=true "
        f"--sink.raw.native-bulk.chunk-rows=500 --sink.raw.predelete.enabled=false "
        f"--trail.state.cleanup-closed.enabled=true --trail.close.debounce.ms=0 --trail.split.idle-close.ms=30000 "
        f"--trail.publish.idle.ms=45000 --trail.publish.interval.ms=45000 --trail.dedup.ttl.ms=1800000 "
        f"--sink.trail.sql.chunk.size=500"
    )


def canonical_services(profile):
    bench = (profile == 'produce-bench')
    return [
        {'name': 'cmt-pg18', 'category': 'container', 'running_in_profile': True, 'image': 'postgres:18',
         'docker_run_cmd': PG_DOCKER_RUN_SAFE, 'ports': ['5433->5432'], 'healthcheck': 'pg_isready -U postgres -d traffic',
         'notes': 'sb=256MB、wal_buffers=32MB、max_slot_wal_keep_size=2GB、--memory=1536m、restart=always；压测期 full_page_writes=off，收尾必须恢复 on。'},
        {'name': 'cmt-kafka', 'category': 'container', 'running_in_profile': True, 'image': 'apache/kafka:3.9.1',
         'docker_run_cmd': KAFKA_DOCKER_RUN, 'ports': ['9092(--network host)', '9093(controller)'], 'healthcheck': 'kafka-topics.sh --list',
         'notes': 'heap=512m、--memory=1GiB、restart=always、retention=3h。'},
        {'name': 'cmt-es', 'category': 'container', 'running_in_profile': True, 'image': 'elasticsearch:7.17.28',
         'docker_run_cmd': ES_DOCKER_RUN, 'ports': ['9200(--network host)'], 'healthcheck': 'GET /_cluster/health',
         'notes': 'heap=256m、--memory=768m、restart=always；produce-bench 模式下空载无 SearchSync 写入。'},
        {'name': 'redis-single', 'category': 'container', 'running_in_profile': True, 'image': 'redis:7',
         'docker_run_cmd': REDIS_DOCKER_RUN, 'ports': ['6379(--network host)'], 'healthcheck': 'redis-cli ping',
         'notes': 'Flink redis.enabled=false 时未连接。'},
        {'name': 'flink_trail_job', 'category': 'jvm', 'running_in_profile': True,
         'cmd_template': flink_template('false' if bench else 'true'), 'match_tokens': ['flink-trail-tools-1.0.0.jar', ' job '],
         'healthcheck': '日志出现 switched from state CREATED to RUNNING 且 JobCli 配置 >=40 行',
         'notes': '本地单 JVM MiniCluster（JobCli job 模式）；用 /proc/<pid>/cmdline 与日志 JobCli 生效配置双记录。'},
        {'name': 'simulator_producer', 'category': 'jvm', 'running_in_profile': True,
         'cmd_template': f"{J} -XX:ActiveProcessorCount=4 -Xms256m -Xmx384m -jar {SIM_JAR} --mode=produce "
                         f"--bootstrap=127.0.0.1:9092 --topic=device-raw-data --rate=5000 --duration=300 --trips=200000 "
                         f"--seed=20261260 --time-scale=600 --dup-rate=0 --late-rate=0 --vehicle-pool=300000 "
                         f"--max-active-trips=500000 --tick-ms=5 --drain-seconds=90 --jdbc-url={PGJ_PLAIN} "
                         f"--jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01",
         'match_tokens': ['flink-trail-simulator-1.0.0.jar', '--mode=produce'], 'healthcheck': '日志 模拟结束 且 failed=0',
         'notes': '跑完即退（produce_done_s）；Run16 口径 seed=20261260、duration=300、drain=90。'},
        {'name': 'search_sync', 'category': 'jvm', 'running_in_profile': not bench,
         'cmd_template': (
             f"{J} -XX:ActiveProcessorCount=2 -Xms128m -Xmx640m -cp {TOOLS_JAR}:{SYNC_JAR} com.ruoyi.flink.sync.SearchSyncJob "
             f"--bootstrap-servers 127.0.0.1:9092 --topics search-sync-v2-flow,search-sync-v2-fee,search-sync-v2-trail "
             f"--group flink-search-sync-prod-final --es http://127.0.0.1:9200 --dlq-topic search-sync-v2-dlq "
             f"--jdbc-url {PGJ_PLAIN} --jdbc-user postgres --jdbc-password pg-test-2026 --schema jl_data01 "
             f"--checkpoint-ms 30000 --sink-parallelism 2"
         ),
         'match_tokens': ['SearchSyncJob'], 'healthcheck': '进程存活且 ES 文档数增长', 'notes': 'produce-bench 必须停止。'},
        {'name': 'cdc', 'category': 'jvm', 'running_in_profile': not bench,
         'cmd_template': (
             f"{J} -Dlogback.configurationFile=/workspace/.local/prod-restore/logback-cdc-info.xml "
             f"-XX:ActiveProcessorCount=2 -Xms64m -Xmx512m -jar {CDC_JAR} --mode=cdc --bootstrap-servers=127.0.0.1:9092 "
             f"--jdbc-url={PGJ_PLAIN} --jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01 "
             f"--slot=car_monit_search_sync_v2 --publication=search_sync_v2_pub "
             f"--offset-file=/workspace/.local/prod-restore/cdc-offsets-<ts>.dat --metrics-port=18081"
         ),
         'match_tokens': ['flink-trail-cdc-1.0.0.jar', '--mode=cdc'], 'healthcheck': 'slot active=true 且 18081 metrics 200',
         'notes': '停止后若不恢复消费，须 drop 非活跃逻辑槽避免 WAL 无限积压（34 号脚本生产恢复时自动重建槽）。'},
        {'name': 'outbox_relay', 'category': 'jvm', 'running_in_profile': not bench,
         'cmd_template': (
             f"{J} -XX:ActiveProcessorCount=1 -Xms64m -Xmx256m -jar {CDC_JAR} --mode=outbox "
             f"--bootstrap-servers=127.0.0.1:9092 --jdbc-url={PGJ_PLAIN} --jdbc-user=postgres --jdbc-password=pg-test-2026 "
             f"--schema=jl_data01 --batch=200 --metrics-port=18082"
         ),
         'match_tokens': ['flink-trail-cdc-1.0.0.jar', '--mode=outbox'], 'healthcheck': '18082 metrics 200',
         'notes': '仅当 Flink sink.outbox.enabled=true 时有效。'},
        {'name': 'api_9902', 'category': 'jvm', 'running_in_profile': not bench, 'cwd': ROOT,
         'cmd_template': f"{J} -Xms256m -Xmx640m -jar {API_JAR} --server.port=9902",
         'match_tokens': ['pro-business-api-1.0.jar'], 'healthcheck': 'GET :9902 业务接口',
         'notes': '完整 Spring 环境变量以 deploy/repro/opt3/34_restore_prod_final.py 的 start_api() 为准。'},
        {'name': 'backend_9989', 'category': 'jvm', 'running_in_profile': not bench, 'cwd': '/workspace/car-monit-backend',
         'cmd_template': f"{J} -Xms256m -Xmx640m -jar {BE_JAR} --server.port=9989",
         'match_tokens': ['ruoyi-admin.jar'], 'healthcheck': 'GET :9989/captchaImage',
         'notes': 'Spring/Redis/JWT 环境变量以 34_restore_prod_final.py 的 start_backend() 为准。'},
        {'name': 'front_8080', 'category': 'node', 'running_in_profile': not bench, 'cwd': '/workspace/car-monit-front-new',
         'cmd_template': '/usr/bin/node node_modules/@vue/cli-service/bin/vue-cli-service.js serve --port 8080',
         'match_tokens': ['vue-cli-service', 'serve'], 'healthcheck': 'GET :8080/ 与 :8080/dev-api/captchaImage',
         'notes': 'NODE_OPTIONS=--max-old-space-size=768 --openssl-legacy-provider，VUE_APP_PROXY_TARGET=http://127.0.0.1:9989'},
    ]


def subprocess_json(argv):
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=15)
        return json.loads(r.stdout) if r.returncode == 0 and r.stdout.strip() else None
    except Exception:
        return None


def record(profile, out_path):
    services = canonical_services(profile)
    for svc in services:
        if svc['category'] != 'container':
            continue
        r = subprocess_json(['docker', 'inspect', svc['name']])
        if isinstance(r, list):
            r = r[0] if r else None
        if not r:
            svc.update({'running_now': False, 'recorded_source': 'template_container_absent'})
            continue
        svc['running_now'] = (r.get('State', {}).get('Status') == 'running')
        svc['recorded_source'] = 'docker inspect (live)'
        hc = r.get('HostConfig', {})
        svc['live_config'] = {
            'image': r.get('Config', {}).get('Image'), 'cmd': r.get('Config', {}).get('Cmd'),
            'entrypoint': r.get('Config', {}).get('Entrypoint'), 'env': r.get('Config', {}).get('Env'),
            'memory_bytes': hc.get('Memory'), 'restart_policy': hc.get('RestartPolicy', {}).get('Name'),
            'network_mode': hc.get('NetworkMode'), 'binds': hc.get('Binds'),
            'port_bindings': hc.get('PortBindings'), 'started_at': r.get('State', {}).get('StartedAt'),
            'restart_count': r.get('RestartCount'),
        }

    procs = []
    for p in os.listdir('/proc'):
        if not p.isdigit():
            continue
        try:
            argv = [a.decode('utf-8', 'ignore') for a in open(f'/proc/{p}/cmdline', 'rb').read().split(b'\0') if a]
            if not argv:
                continue
            rss = 0
            for ln in open(f'/proc/{p}/status'):
                if ln.startswith('VmRSS:'):
                    rss = int(ln.split()[1]) // 1024
                    break
            procs.append((int(p), argv, os.readlink(f'/proc/{p}/cwd'), rss))
        except Exception:
            pass
    for svc in services:
        if svc['category'] == 'container':
            continue
        toks = svc.get('match_tokens', [])
        matches = [(pid, argv, cwd, rss) for (pid, argv, cwd, rss) in procs
                   if all(t in ' '.join(argv) for t in toks)]
        if matches:
            pid, argv, cwd, rss = matches[0]
            full_cmd = ' '.join(argv)
            svc.update({'running_now': True, 'recorded_source': f'/proc/{pid}/cmdline (live)', 'pid': pid,
                        'argv': argv, 'command': full_cmd, 'cwd': cwd, 'rss_mb': rss})
        else:
            svc.update({'running_now': False, 'recorded_source': 'template (process not running)',
                        'command': svc['cmd_template'], 'argv': None})
    unexpected_running = [s['name'] for s in services if s.get('running_now') and not s['running_in_profile']]
    stopped_required_containers = [s['name'] for s in services
                                   if s['category'] == 'container' and s['running_in_profile'] and not s.get('running_now')]
    for svc in services:
        svc['expected_state_match'] = not (svc['name'] in unexpected_running or svc['name'] in stopped_required_containers)
    out = {
        'schema_version': SCHEMA,
        'critical_states_ok': (not unexpected_running) and (not stopped_required_containers),
        'unexpected_running_services': unexpected_running,
        'stopped_required_containers': stopped_required_containers,
        'recorded_at': time.strftime('%Y-%m-%d %H:%M:%S %z'),
        'profile': profile,
        'profile_note': ('produce-bench: 仅 PG/Kafka/ES(空载)/Redis 四容器 + 1 Flink + 1 模拟器；其余 Java 服务全部停止'
                         if profile == 'produce-bench' else 'prod: 全链路含 SearchSync/CDC/OutboxRelay/三端'),
        'services': services,
    }
    if out_path:
        os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
        json.dump(out, open(out_path, 'w'), ensure_ascii=False, indent=2)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', required=True)
    ap.add_argument('--profile', choices=['produce-bench', 'prod'], default='produce-bench')
    args = ap.parse_args()
    d = record(args.profile, args.out)
    n_up = sum(1 for s in d['services'] if s.get('running_now'))
    print(f"manifest written: {args.out} profile={d['profile']} services={len(d['services'])} running_now={n_up}")


if __name__ == '__main__':
    main()

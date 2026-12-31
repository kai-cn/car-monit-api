#!/usr/bin/env bash
# opt3 核心数据链路持久启动脚本（PG 18 + Flink TrailPipelineJob，可含 OutboxRelay）。
#
# 用法：
#   bash 02_start_stack.sh              # 启动/重启 Flink（PG 若未运行则按优化参数重建容器）
#   GROUP_ID=flink-trail-opt3-v22 MODE=produce10m bash 02_start_stack.sh
#   RESTORE_PROD=1 bash 02_start_stack.sh   # 收尾恢复模式：开启 outbox（关闭前请先自行恢复 full_page_writes=on）
#
# 参数固化说明（均为实测调优结论）：
#   - PG: shared_buffers=1536MB（沙箱 8GiB cgroup 内平衡 Flink/Kafka 页缓存），work_mem=32MB，
#         maintenance_work_mem=512MB，wal_buffers=256MB，wal_compression=pglz（消除 WALWrite LWLock 争抢），
#         synchronous_commit=off，autovacuum=on（scale_factor=0.05，防死元组膨胀）。
#         压测灌数期间 full_page_writes=off；收尾必须 RESTORE_FULL_PAGE_WRITES=1（默认恢复 on）。
#   - Flink JVM: Xms/Xmx 2048m（10M 长跑给 producer 留内存）或 2560m，MetaspaceSize=512m / Max=1g
#         （消除 Metaspace 扩容触发的周期 Full GC），G1NewSizePercent=30~40（需 UnlockExperimentalVMOptions），
#         -XX:ActiveProcessorCount=4 匹配 4 vCPU cgroup 配额。
#   - 数据正确性关键：produce 大流量压测使用全新 group-id + --startup-mode=latest，
#         切勿重用落后 committed offset 的旧 group 造成半截行程重放。
set -euo pipefail

ROOT=/workspace/car-monit-api
cd "$ROOT"
export PGPASSWORD=pg-test-2026

MODE=${MODE:-bench}                 # bench（关 outbox/关预删）或 prod（开 outbox/开预删）
GROUP_ID=${GROUP_ID:-flink-trail-opt3-v22}
RECREATE_PG=${RECREATE_PG:-0}
RESTORE_FULL_PAGE_WRITES=${RESTORE_FULL_PAGE_WRITES:-0}

if [ "$RECREATE_PG" = "1" ] || ! docker ps --format '{{.Names}}' | grep -qx cmt-pg18; then
  docker rm -f cmt-pg18 >/dev/null 2>&1 || true
  FPW=off
  if [ "$RESTORE_FULL_PAGE_WRITES" = "1" ]; then FPW=on; fi
  docker run -d --name cmt-pg18 \
    -e POSTGRES_PASSWORD=pg-test-2026 -e POSTGRES_DB=traffic -e TZ=Asia/Shanghai \
    -v /workspace/pgdata:/var/lib/postgresql -p 5433:5432 --shm-size=256m \
    postgres:18 postgres \
    -c shared_preload_libraries=pg_stat_statements \
    -c shared_buffers=1536MB -c work_mem=32MB -c maintenance_work_mem=512MB -c effective_cache_size=4GB \
    -c max_wal_size=4GB -c min_wal_size=512MB -c checkpoint_timeout=30min -c checkpoint_completion_target=0.9 \
    -c wal_buffers=256MB -c wal_compression=pglz \
    -c wal_level=logical -c max_wal_senders=10 -c max_replication_slots=10 \
    -c max_parallel_maintenance_workers=2 -c max_parallel_workers_per_gather=0 \
    -c max_worker_processes=8 -c max_parallel_workers=8 \
    -c random_page_cost=1.1 -c effective_io_concurrency=200 -c synchronous_commit=off \
    -c max_connections=100 -c max_locks_per_transaction=128 \
    -c autovacuum=on -c autovacuum_max_workers=2 -c autovacuum_naptime=30s \
    -c autovacuum_vacuum_scale_factor=0.05 -c autovacuum_analyze_scale_factor=0.05 \
    -c autovacuum_vacuum_cost_delay=10ms -c autovacuum_vacuum_cost_limit=1000 \
    -c full_page_writes=$FPW
  for i in $(seq 1 60); do
    if docker exec cmt-pg18 pg_isready -U postgres -d traffic >/dev/null 2>&1; then break; fi
    sleep 1
  done
fi

# 停掉旧 Flink 作业（仅匹配 flink-trail-tools 的 job 进程，不自杀）
python3 - <<'PY'
import os, signal, time
pids = []
for p in os.listdir('/proc'):
    if p.isdigit() and open(f'/proc/{p}/comm').read().strip() == 'java':
        c = open(f'/proc/{p}/cmdline', 'rb').read().decode(errors='ignore')
        if 'flink-trail-tools-1.0.0.jar' in c and '\x00job\x00' in c:
            pids.append(int(p))
for pid in pids:
    os.kill(pid, signal.SIGTERM)
for _ in range(20):
    if all(not os.path.exists(f'/proc/{pid}') for pid in pids):
        break
    time.sleep(1)
PY

if [ "$MODE" = "prod" ]; then
  OUTBOX_ENABLED=true
  PREDELETE_ENABLED=true
  CLOSE_DEBOUNCE=0
else
  OUTBOX_ENABLED=false
  PREDELETE_ENABLED=false
  CLOSE_DEBOUNCE=10000
fi

mkdir -p /workspace/.local/logs
exec /usr/lib/jvm/java-21-openjdk-amd64/bin/java \
  -XX:ActiveProcessorCount=4 -Dlogback.configurationFile=/workspace/.local/logback-info.xml \
  -Xms2048m -Xmx2048m -XX:MetaspaceSize=512m -XX:MaxMetaspaceSize=1g -XX:CompressedClassSpaceSize=512m \
  -XX:+UnlockExperimentalVMOptions -XX:G1NewSizePercent=30 -XX:G1MaxNewSizePercent=40 \
  -jar car-monit-flink/flink-trail-tools/target/flink-trail-tools-1.0.0.jar job \
  --kafka-bootstrap=127.0.0.1:9092 --kafka-topic=device-raw-data \
  --group-id="$GROUP_ID" --startup-mode="${STARTUP_MODE:-latest}" \
  --restore-savepoint="${RESTORE_SAVEPOINT:-}" \
  --trail.lookup.entime.window.days="${LOOKUP_WINDOW_DAYS:-0}" \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01&reWriteBatchedInserts=true' \
  --jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01 \
  --parallelism=4 --checkpoint-dir=file:///workspace/.local/flink-ckpt \
  --job.checkpoint.interval.ms="${CHECKPOINT_MS:-300000}" \
  --redis.enabled=false --sink.outbox.enabled=$OUTBOX_ENABLED --sink.raw.archive.enabled=false \
  --jdbc.batch.size=4000 --jdbc.flush.interval.ms=3000 \
  --sink.raw.native-bulk.enabled=true --sink.raw.native-bulk.chunk-rows=500 \
  --sink.raw.predelete.enabled=$PREDELETE_ENABLED \
  --trail.state.cleanup-closed.enabled=true --trail.close.debounce.ms=$CLOSE_DEBOUNCE \
  --trail.split.idle-close.ms=30000 --trail.publish.idle.ms=45000 --trail.publish.interval.ms=45000 \
  --trail.dedup.ttl.ms=1800000 --sink.trail.sql.chunk.size=500

#!/usr/bin/env bash
# 实时轨迹展示链路实测（produce -> Kafka -> Flink -> Redis trail:live -> API syncCurrentTrack
#   -> car_curent_trail -> backend syncCurrentTrack -> car_info -> /manager/bigScreen/carLocation）
# 前置：cmt-pg18 / redis-single 已启动，jl_data01 opt2 结构就位；api:9902 / backend:9989 已启动。
# 输出：OUT_DIR/logs/realtime-*.log + realtime-chain.json（由 94a 脚本写）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261227-opt2-200m-trail-perf/run}"
JAVA21=/root/.sdkman/candidates/java/21.0.13.1.2-amzn
export PGPASSWORD=pg-test-2026
mkdir -p "$OUT/logs"
PSQL=(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1)

echo "[$(date '+%F %T')] 1/5 启动 Kafka（apache/kafka:3.9.0 KRaft）"
if ! docker ps --format '{{.Names}}' | grep -q '^cmt-kafka$'; then
  docker rm -f cmt-kafka >/dev/null 2>&1 || true
  docker run -d --name cmt-kafka --network host \
    -e KAFKA_NODE_ID=1 -e KAFKA_PROCESS_ROLES=broker,controller \
    -e KAFKA_CONTROLLER_QUORUM_VOTERS=1@127.0.0.1:9093 \
    -e KAFKA_LISTENERS=PLAINTEXT://:9092,CONTROLLER://:9093 \
    -e KAFKA_ADVERTISED_LISTENERS=PLAINTEXT://127.0.0.1:9092 \
    -e KAFKA_LISTENER_SECURITY_PROTOCOL_MAP=CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT \
    -e KAFKA_CONTROLLER_LISTENER_NAMES=CONTROLLER \
    -e KAFKA_INTER_BROKER_LISTENER_NAME=PLAINTEXT \
    -e KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR=1 \
    -e KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR=1 \
    -e KAFKA_TRANSACTION_STATE_LOG_MIN_ISR=1 \
    -e KAFKA_AUTO_CREATE_TOPICS_ENABLE=true \
    apache/kafka:3.9.0
  sleep 15
fi
docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 \
  --create --if-not-exists --topic device-raw-data --partitions 4 --replication-factor 1 >/dev/null 2>&1 || true

echo "[$(date '+%F %T')] 2/5 启动 Flink 轨迹作业（ToolCli job，写 PG + Redis trail:live）"
TOOLS_JAR="$ROOT/car-monit-flink/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
"$JAVA21/bin/java" -Xms256m -Xmx1024m -jar "$TOOLS_JAR" job \
  --kafka-bootstrap=127.0.0.1:9092 --kafka-topic=device-raw-data \
  --group-id=flink-trail-200m-realtime --startup-mode=earliest \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01' \
  --jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01 --parallelism=2 \
  --trail.publish.interval.ms=2000 --trail.publish.idle.ms=5000 \
  --job.checkpoint.interval.ms=5000 --job.checkpoint.min-pause.ms=1000 \
  --job.watermark.seconds=120 --job.watermark.idleness.seconds=15 \
  --trail.split.idle-close.ms=60000 --trail.split.close-on-exit=true \
  --redis.enabled=true --redis.host=127.0.0.1 --redis.port=6379 \
  --sink.outbox.enabled=false --sink.raw.archive.enabled=false \
  >"$OUT/logs/realtime-flink-job.log" 2>&1 &
echo $! >"$OUT/logs/realtime-flink.pid"
for i in $(seq 1 60); do
  if grep -q "JOB_READY" "$OUT/logs/realtime-flink-job.log" 2>/dev/null; then break; fi
  sleep 2
done
grep -E "JOB_READY|ERROR|Exception" "$OUT/logs/realtime-flink-job.log" | head -5 || true

echo "[$(date '+%F %T')] 3/5 produce 造数（rate=3 trips/s, duration=90s, time-scale=60, start=now-12h）"
START_UTC=$(date -u -d '12 hours ago' +%Y-%m-%dT%H:%M:%SZ)
"$JAVA21/bin/java" -Xmx768m -jar "$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar" \
  --mode=produce --bootstrap=127.0.0.1:9092 --topic=device-raw-data \
  --network-source=db --jdbc-url='jdbc:postgresql://127.0.0.1:5433/traffic' \
  --jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01 \
  --rate=3 --duration=90 --time-scale=60 --start="$START_UTC" \
  --dup-rate=0.02 --late-rate=0 --drain-seconds=30 --vehicle-pool=50000 \
  --seed=20261227 --metrics-csv="$OUT/logs/realtime-produce-metrics.csv" \
  >"$OUT/logs/realtime-produce.log" 2>&1 || true
tail -3 "$OUT/logs/realtime-produce.log"

echo "[$(date '+%F %T')] 4/5 等 Flink 消费/落库/写 Redis"
sleep 25
docker exec redis-single redis-cli --scan --pattern 'trail:live:*' 2>/dev/null | wc -l | tee "$OUT/logs/realtime-redis-live-count.txt"
"${PSQL[@]}" -Atc "select count(*), max(extime) from jl_data01.zdata_trail_fitting where extime >= '2026-12-01';" \
  | tee "$OUT/logs/realtime-pg-new-rows.txt"

echo "[$(date '+%F %T')] 5/5 重点车辆种子 + API/backend syncCurrentTrack（94a）"
python3 "$ROOT/deploy/repro/94a_realtime_chain.py" 2>&1 | tee "$OUT/logs/realtime-chain.log"
echo "[94_realtime_trail_e2e] DONE $(date '+%F %T')"

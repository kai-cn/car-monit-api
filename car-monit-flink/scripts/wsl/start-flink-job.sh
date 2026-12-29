#!/usr/bin/env bash
# @description 启动 WSL 内 Flink 轨迹作业（本地 MiniCluster，消费 device-raw-data 写 PG + Redis）。
#              运行期 jar 从 /srv/car-monit/runtime/flink 读取，日志/PID 写入 /srv/car-monit/logs/flink。
# @author Tencent Hunyuan Hy
# @date 2026-12-29 14:40:00
# @usage bash /srv/car-monit/runtime/flink/start-flink-job.sh
set -uo pipefail
FLINK_RUNTIME_DIR="${FLINK_RUNTIME_DIR:-/srv/car-monit/runtime/flink}"
FLINK_LOG_DIR="${FLINK_LOG_DIR:-/srv/car-monit/logs/flink}"
JAR="$FLINK_RUNTIME_DIR/flink-trail-tools-1.0.0.jar"
LOG="$FLINK_LOG_DIR/flink-trail-job.log"
PIDFILE="$FLINK_LOG_DIR/flink-trail-job.pid"
JAVA=/usr/lib/jvm/java-21/bin/java
PGPASS=${PGPASSWORD:-pg-test-2026}
mkdir -p "$FLINK_LOG_DIR"
[ -f "$JAR" ] || { echo "缺少 jar: $JAR（先执行 build-flink.sh）" >&2; exit 2; }

pkill -f 'flink-trail-tools-1.0.0.jar job' 2>/dev/null || true
sleep 1
: > "$LOG"
nohup "$JAVA" -Xms256m -Xmx1024m -Dfile.encoding=UTF-8 -jar "$JAR" job \
  --kafka-bootstrap=127.0.0.1:9092 \
  --kafka-topic=device-raw-data \
  --group-id="${GROUP_ID:-flink-trail-wsl-20261225}" \
  --startup-mode=earliest \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01' \
  --jdbc-user=postgres \
  --jdbc-password="$PGPASS" \
  --schema=jl_data01 \
  --parallelism=2 \
  --trail.publish.interval.ms=2000 \
  --trail.publish.idle.ms=5000 \
  --job.checkpoint.interval.ms=5000 \
  --job.checkpoint.min-pause.ms=1000 \
  --job.watermark.seconds=120 \
  --job.watermark.idleness.seconds=15 \
  --trail.split.idle-close.ms=60000 \
  --trail.split.close-on-exit=true \
  --redis.enabled=true \
  --redis.host=127.0.0.1 \
  --redis.port=6379 \
  --sink.outbox.enabled=false \
  --sink.raw.archive.enabled=false \
  >> "$LOG" 2>&1 &
echo $! > "$PIDFILE"
echo "started pid=$(cat "$PIDFILE"), log=$LOG"

for i in $(seq 1 90); do
  if grep -q 'JOB_READY' "$LOG" 2>/dev/null; then
    echo "JOB_READY detected after ${i}s"
    grep 'JOB_READY' "$LOG" | tail -1
    exit 0
  fi
  if ! kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
    echo "job process exited early; last log:"
    tail -40 "$LOG"
    exit 1
  fi
  sleep 1
done
echo "timeout waiting JOB_READY; last log:"
tail -40 "$LOG"
exit 2

#!/usr/bin/env bash
# 启动 WSL 内 Flink 轨迹作业（本地 MiniCluster，消费 device-raw-data 写 PG + Redis）
# 用法：bash wsl_start_flink_job.sh
set -uo pipefail
DEPLOY_DIR=/srv/car-monit/flink-deploy
JAR="$DEPLOY_DIR/flink-trail-tools-1.0.0.jar"
LOG="$DEPLOY_DIR/flink-trail-job.log"
PIDFILE="$DEPLOY_DIR/flink-trail-job.pid"
JAVA=/usr/lib/jvm/java-21/bin/java
PGPASS=${PGPASSWORD:-pg-test-2026}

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
echo "started pid=$(cat $PIDFILE), log=$LOG"

for i in $(seq 1 90); do
  if grep -q 'JOB_READY' "$LOG" 2>/dev/null; then
    echo "JOB_READY detected after ${i}s"
    grep 'JOB_READY' "$LOG" | tail -1
    exit 0
  fi
  if ! kill -0 "$(cat $PIDFILE)" 2>/dev/null; then
    echo "job process exited early; last log:"
    tail -40 "$LOG"
    exit 1
  fi
  sleep 1
done
echo "timeout waiting JOB_READY; last log:"
tail -40 "$LOG"
exit 2

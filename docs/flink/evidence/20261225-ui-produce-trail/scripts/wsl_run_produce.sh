#!/usr/bin/env bash
# WSL 内运行模拟器 produce 按业务时间节拍逐点造数（写入 Kafka device-raw-data）
# 用法：bash wsl_run_produce.sh
set -uo pipefail
DEPLOY=/srv/car-monit/flink-deploy
JAVA=/usr/lib/jvm/java-21/bin/java
JAR="$DEPLOY/flink-trail-simulator-1.0.0.jar"
LOG="$DEPLOY/produce-wsl.log"
METRICS="$DEPLOY/produce-metrics.csv"
PGPASS=${PGPASSWORD:-pg-test-2026}
START=${START:-$(date -u -d '12 hours ago' +%Y-%m-%dT%H:%M:%SZ)}
RATE=${RATE:-3}
DURATION=${DURATION:-120}
TIME_SCALE=${TIME_SCALE:-60}
DRAIN=${DRAIN:-30}

: > "$LOG"
: > "$METRICS"
echo "produce start: START=$START RATE=$RATE DURATION=$DURATION TIME_SCALE=$TIME_SCALE DRAIN=$DRAIN" | tee -a "$LOG"
"$JAVA" -Xms256m -Xmx768m -Dfile.encoding=UTF-8 -jar "$JAR" \
  --mode=produce \
  --bootstrap=127.0.0.1:9092 \
  --topic=device-raw-data \
  --network-source=db \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5433/traffic' \
  --jdbc-user=postgres \
  --jdbc-password="$PGPASS" \
  --schema=jl_data01 \
  --rate="$RATE" \
  --duration="$DURATION" \
  --time-scale="$TIME_SCALE" \
  --start="$START" \
  --dup-rate=0.02 \
  --late-rate=0 \
  --drain-seconds="$DRAIN" \
  --vehicle-pool=50000 \
  --seed=20261225 \
  --metrics-csv="$METRICS" >> "$LOG" 2>&1
rc=$?
echo "produce rc=$rc"
grep -E "开始按业务节拍|路网|行程|trips|sent|failed|完成|结束|ERROR|Exception" "$LOG" | tail -25
exit $rc

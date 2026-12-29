#!/usr/bin/env bash
# @description WSL 内运行模拟器 produce 按业务时间节拍逐点造数（写入 Kafka device-raw-data）。
#              jar 从 /srv/car-monit/runtime/flink 读取，日志/指标写入 /srv/car-monit/logs/flink。
# @author Tencent Hunyuan Hy
# @date 2026-12-29 14:40:00
# @usage bash /srv/car-monit/runtime/flink/run-produce.sh
set -uo pipefail
FLINK_RUNTIME_DIR="${FLINK_RUNTIME_DIR:-/srv/car-monit/runtime/flink}"
FLINK_LOG_DIR="${FLINK_LOG_DIR:-/srv/car-monit/logs/flink}"
mkdir -p "$FLINK_LOG_DIR"
JAVA=/usr/lib/jvm/java-21/bin/java
JAR="$FLINK_RUNTIME_DIR/flink-trail-simulator-1.0.0.jar"
LOG="$FLINK_LOG_DIR/produce-wsl.log"
METRICS="$FLINK_LOG_DIR/produce-metrics.csv"
PGPASS=${PGPASSWORD:-pg-test-2026}
START=${START:-$(date -u -d '12 hours ago' +%Y-%m-%dT%H:%M:%SZ)}
RATE=${RATE:-3}
DURATION=${DURATION:-120}
TIME_SCALE=${TIME_SCALE:-60}
DRAIN=${DRAIN:-30}
[ -f "$JAR" ] || { echo "缺少 jar: $JAR（先执行 build-flink.sh）" >&2; exit 2; }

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

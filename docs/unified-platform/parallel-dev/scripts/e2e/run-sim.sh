#!/usr/bin/env bash
set -u
cd /workspace/repo
export JAVA_HOME=/opt/jdk-21.0.13.1+2
export PATH="$JAVA_HOME/bin:$PATH"
SIM=car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar
RATE="${1:-200}"; DUR="${2:-180}"; N="${3:-3}"
pids=()
for i in $(seq 1 "$N"); do
  java -Xmx256m -Xms256m -jar "$SIM" --mode=produce --bootstrap=127.0.0.1:9092 --topic=device-raw-data \
    --rate="$RATE" --duration="$DUR" --time-scale=1 --seed=$((20261200+i)) \
    > "/workspace/e2e/sim-$i.log" 2>&1 &
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done
grep -h '模拟结束' /workspace/e2e/sim-*.log

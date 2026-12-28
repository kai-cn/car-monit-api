#!/usr/bin/env bash
# 复现：在 jl_seedcheck schema 下对 simulator 支持的全部 13 张表造数（opt2 布局 + ext 1:1）
# 用法：bash 02_generate_all.sh [日志输出路径]
set -euo pipefail

API_ROOT=${API_ROOT:-/workspace/car-monit-api}
JAVA_HOME=/opt/jdks/jdk21
JAR="$API_ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
PG="postgresql://postgres:pg-test-2026@127.0.0.1:5433/traffic"
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
LOG=${1:-$SCRIPT_DIR/../logs/02_generate_all.log}

psql "$PG" -v ON_ERROR_STOP=1 -f "$(dirname "$0")/02_truncate_seedcheck.sql" >/dev/null

cd "$API_ROOT/car-monit-flink"
env JAVA_HOME="$JAVA_HOME" "$JAVA_HOME/bin/java" -Xmx2g \
  -jar "$JAR" \
  --mode=bulk --opt2=true \
  --tables=gantry,prov,station,service,weight,fee,enter,exit \
  --rows=2000 \
  --table-rows=gantry=2000,prov=500,station=500,service=100,weight=300,fee=2000,enter=500,exit=500,trail=500 \
  --seed-trails=true --days=90 --end=2025-11-30T15:59:59Z \
  --threads=4 --vehicle-pool=200 --copy-format=binary --commit-rows=0 --skip-analyze=true \
  --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user=postgres --jdbc-password=pg-test-2026 \
  --schema=jl_seedcheck 2>&1 | tee "$LOG"

#!/usr/bin/env bash
# @description 接口压测脚本。默认对门架抓拍流水查询接口做基准压测，
#              可通过 API_URL/API_QUERY 切换到收费流水、车辆轨迹查询接口。
# @author deepseek-v4.1-flash
# @date 2026-12-02
# @usage
#   ./scripts/load-test.sh
#   API_URL=http://127.0.0.1:9902/carTrackQueryByCarNo API_QUERY='pageNum=1&pageSize=20&envehicleid=赣' ./scripts/load-test.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAR="${ROOT}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"

API_URL="${API_URL:-http://127.0.0.1:9902/base/snapshotflow/list}"
API_QUERY="${API_QUERY:-pageNum=1&pageSize=20}"
THREADS="${THREADS:-16}"
DURATION="${DURATION:-60}"
TIMEOUT_MS="${TIMEOUT_MS:-10000}"

if [[ ! -f "${JAR}" ]]; then
  mvn -f "${ROOT}/pom.xml" -B -ntp -DskipTests package
fi

echo "[load] ${API_URL}?${API_QUERY} threads=${THREADS} duration=${DURATION}s"
java -Dfile.encoding=UTF-8 -jar "${JAR}" loadtest \
  --url="${API_URL}" \
  --query="${API_QUERY}" \
  --threads="${THREADS}" \
  --duration="${DURATION}" \
  --timeout="${TIMEOUT_MS}"

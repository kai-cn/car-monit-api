#!/usr/bin/env bash
# @description 本地/CI 端到端联调脚本。无 Docker 环境下用内嵌 Kafka + 内嵌 PostgreSQL
#              跑通「模拟生产 → Kafka → Flink → GaussDB」全链路，并产出校验报告与地图预览。
# @author deepseek-v4.1-flash
# @date 2026-12-02
# @usage ./scripts/run-local-e2e.sh [duration=40] [rate=4]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DURATION="${1:-40}"
RATE="${2:-4}"
OUT="${OUT:-${ROOT}/target/e2e}"

JAR="${ROOT}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
if [[ ! -f "${JAR}" ]]; then
  echo "[e2e] 构建工具包..."
  mvn -f "${ROOT}/pom.xml" -B -ntp -DskipTests package
fi

echo "[e2e] duration=${DURATION}s rate=${RATE} out=${OUT}"
java -Dfile.encoding=UTF-8 -Xmx2g -jar "${JAR}" e2e \
  --duration="${DURATION}" \
  --rate="${RATE}" \
  --out="${OUT}"

echo "[e2e] 报告: ${OUT}/verify-report.txt"
echo "[e2e] 地图: ${OUT}/trail-map-preview.html"

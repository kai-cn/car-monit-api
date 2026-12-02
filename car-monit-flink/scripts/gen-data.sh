#!/usr/bin/env bash
# @description 千万级仿真数据生成脚本。按现有 ODS 表与轨迹表结构生成时空自洽的数据，
#              使用 COPY 协议写入，支持并行度与时间跨度配置。
#              生产 GaussDB 建议在业务低峰执行，并在导入前评估磁盘与 WAL 容量。
# @author deepseek-v4.1-flash
# @date 2026-12-02
# @usage
#   export JDBC_URL='jdbc:postgresql://127.0.0.1:5432/RuoYi?currentSchema=jl_data01'
#   export JDBC_USER=gaussdb JDBC_PASSWORD=******
#   ./scripts/gen-data.sh 10000000 8 90
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROWS="${1:-1000000}"
THREADS="${2:-4}"
DAYS="${3:-90}"
SEED="${SEED:-20261202}"
JAR="${ROOT}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"

: "${JDBC_URL:?请设置 JDBC_URL（GaussDB/PostgreSQL 连接串）}"
JDBC_USER="${JDBC_USER:-gaussdb}"
JDBC_PASSWORD="${JDBC_PASSWORD:-}"

if [[ ! -f "${JAR}" ]]; then
  mvn -f "${ROOT}/pom.xml" -B -ntp -DskipTests package
fi

echo "[gen] rows/table=${ROWS} threads=${THREADS} days=${DAYS} seed=${SEED}"
java -Dfile.encoding=UTF-8 -Xmx4g -jar "${JAR}" gen \
  --jdbc-url="${JDBC_URL}" \
  --jdbc-user="${JDBC_USER}" \
  --jdbc-password="${JDBC_PASSWORD}" \
  --rows="${ROWS}" \
  --threads="${THREADS}" \
  --days="${DAYS}" \
  --seed="${SEED}" \
  --seed-trails=true

echo "[gen] 完成。建议执行 ANALYZE 以刷新统计信息："
echo "      psql \"\${JDBC_URL}\" -c 'ANALYZE;'"

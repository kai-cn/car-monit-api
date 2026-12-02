#!/usr/bin/env bash
# @description 轨迹一致性校验脚本。校验 7 类流水入库、cid 唯一、trailpoints 结构、
#              时间单调、坐标完整、速度物理可达与完整轨迹出入口证据。
# @author deepseek-v4.1-flash
# @date 2026-12-02
# @usage JDBC_URL='jdbc:postgresql://127.0.0.1:5432/RuoYi?currentSchema=jl_data01' ./scripts/verify.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAR="${ROOT}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
REPORT="${REPORT:-${ROOT}/target/verify-report.txt}"

: "${JDBC_URL:?请设置 JDBC_URL}"
JDBC_USER="${JDBC_USER:-gaussdb}"
JDBC_PASSWORD="${JDBC_PASSWORD:-}"

java -Dfile.encoding=UTF-8 -jar "${JAR}" verify \
  --jdbc-url="${JDBC_URL}" \
  --jdbc-user="${JDBC_USER}" \
  --jdbc-password="${JDBC_PASSWORD}" \
  --report="${REPORT}"

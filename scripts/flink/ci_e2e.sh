#!/usr/bin/env bash
# Flink 轨迹作业 CI 辅助脚本：等待依赖服务 -> 单测 -> E2E -> 打包。
# 用法：bash scripts/flink/ci_e2e.sh [wait|unit|e2e|package|all]
set -euo pipefail

MODE="${1:-all}"
MVN="${MVN:-mvn}"
UNIT_ARGS=(-B -ntp -pl pro-business-api -am test -DskipTests=false -DfailIfNoTests=false)
E2E_ARGS=(-B -ntp -pl pro-business-api -am test -DskipTests=false -DfailIfNoTests=false)

wait_port() {
  local port="$1" name="$2"
  for _ in $(seq 1 90); do
    if (echo >"/dev/tcp/127.0.0.1/${port}") >/dev/null 2>&1; then
      echo "[ci] ${name} 已就绪 (${port})"
      return 0
    fi
    sleep 2
  done
  echo "[ci] ${name} 等待超时 (${port})" >&2
  return 1
}

case "${MODE}" in
  wait)
    wait_port 9092 kafka
    wait_port 5432 postgres
    wait_port 6379 redis
    ;;
  unit)
    "${MVN}" "${UNIT_ARGS[@]}"
    ;;
  e2e)
    "${MVN}" "${E2E_ARGS[@]}" -Dtest=VehicleTrailFlinkE2EIT
    "${MVN}" "${E2E_ARGS[@]}" -Dtest=VehicleTrailSimulatorE2EIT
    ;;
  package)
    "${MVN}" -B -ntp -pl pro-business-api,iot-simulator -am -DskipTests package
    ;;
  all)
    bash "$0" wait
    bash "$0" unit
    bash "$0" e2e
    bash "$0" package
    ;;
  *)
    echo "未知模式: ${MODE}" >&2
    exit 2
    ;;
esac

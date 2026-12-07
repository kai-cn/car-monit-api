#!/usr/bin/env bash
# ============================================================================
# 对抗性测试入口：发送构造事件 → 等待 Flink 处理 → 断言 DB/DLQ。
#
# 前置：
#   - Kafka/PostgreSQL 可访问（默认 127.0.0.1）
#   - Flink 作业已启动并消费 device-raw-data
#   - python3 已安装 kafka-python / psycopg2-binary
#
# 用法：
#   ./scripts/adversarial.sh                 # 跑全部用例
#   ./scripts/adversarial.sh dup ooo reopen  # 只跑指定用例
#   WAIT=15 ./scripts/adversarial.sh         # 加大等待时间（数据量大时）
#
# 产物：
#   docs/flink/evidence/<date>-adversarial/<case>.json
#   docs/flink/evidence/<date>-adversarial/summary.json
# ============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${ROOT}/scripts/adversarial/producer.py"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="${OUT:-${ROOT}/../docs/flink/evidence/${STAMP}-adversarial}"
WAIT="${WAIT:-10}"
mkdir -p "${OUT}"

export KAFKA_BOOTSTRAP="${KAFKA_BOOTSTRAP:-127.0.0.1:9092}"
export PGHOST="${PGHOST:-127.0.0.1}" PGPORT="${PGPORT:-5432}"
export PGDATABASE="${PGDATABASE:-ruoyi}" PGUSER="${PGUSER:-gaussdb}" PGPASSWORD="${PGPASSWORD:-gaussdb}"
export PGSCHEMA="${PGSCHEMA:-jl_data01}"

CASES=("$@")
if [[ ${#CASES[@]} -eq 0 ]]; then
  CASES=(dup ooo old noplate badjson legacy noentry crossmonth reopen huge boundary deleted)
fi

echo "[adversarial] cases: ${CASES[*]}" | tee "${OUT}/run.log"
echo "[adversarial] kafka=${KAFKA_BOOTSTRAP} pg=${PGHOST}:${PGPORT}/${PGDATABASE}" | tee -a "${OUT}/run.log"

failed=()
for case in "${CASES[@]}"; do
  echo "=== ${case} ===" | tee -a "${OUT}/run.log"
  set +e
  python3 "${PY}" send-assert --case "${case}" --wait "${WAIT}" \
    > "${OUT}/${case}.json" 2> "${OUT}/${case}.err"
  rc=$?
  set -e
  cat "${OUT}/${case}.json" | tee -a "${OUT}/run.log"
  if [[ ${rc} -ne 0 ]]; then
    failed+=("${case}")
    echo "[adversarial] ${case} FAILED (rc=${rc})" | tee -a "${OUT}/run.log"
  fi
done

python3 - "${OUT}" "${failed[@]}" <<'PY'
import json, os, sys
out = sys.argv[1]
failed = sys.argv[2:]
summary = {"total": len([f for f in os.listdir(out) if f.endswith('.json') and f != 'summary.json']),
           "failed": failed, "passed": not failed}
open(os.path.join(out, "summary.json"), "w", encoding="utf-8").write(
    json.dumps(summary, ensure_ascii=False, indent=2))
print(json.dumps(summary, ensure_ascii=False))
PY

echo "[adversarial] evidence: ${OUT}"
if [[ ${#failed[@]} -gt 0 ]]; then
  exit 1
fi

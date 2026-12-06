#!/usr/bin/env bash
# ============================================================================
# es-backfill-parallel.sh —— 按天分片并行回灌，用于 A9（2000 万文档 ≤30 分钟）
#
# 为什么需要它：
#   单进程 es-backfill 实测约 4.5k~6.2k docs/s，2000 万需要 54~74 分钟，A9 阈值不成立。
#   回灌天然可按时间分片（各片写不同文档），并行不改变语义；本脚本只做「切片 + 并发 +
#   汇总」，底层仍调用同一个 EsBackfillCli，避免两套写 ES 的逻辑漂移。
#
# 用法：
#   ./scripts/es-backfill-parallel.sh \
#     --from=2026-09-06 --to=2026-12-06 --table=trail --workers=4 --batch=2000
#
#   --from/--to  左闭右开（与 es-backfill 一致）
#   --workers    并发进程数（默认 4；ES 单节点建议 ≤4，生产按分片/堆调整）
#   --batch      每个 bulk 的条数（默认 2000）
#   --es / --jdbc-url / --jdbc-user / --jdbc-password / --schema 透传
#
# 退出码：0 全部成功；2 有分片失败（错误明细在各分片日志）
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
JAR="${TOOLS_JAR:-${MODULE_DIR}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar}"
JAVA_BIN="${JAVA_BIN:-${JAVA_HOME:+${JAVA_HOME}/bin/}java}"

ES="${ES:-http://127.0.0.1:9200}"
JDBC_URL="${JDBC_URL:-jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01}"
JDBC_USER="${JDBC_USER:-gaussdb}"
JDBC_PASSWORD="${JDBC_PASSWORD:-gaussdb}"
SCHEMA="${SCHEMA:-jl_data01}"
TABLE="trail"
FROM=""
TO=""
WORKERS=4
BATCH=2000
OUT_DIR="${OUT_DIR:-/tmp/es-backfill-parallel-$(date +%Y%m%d-%H%M%S)}"

for arg in "$@"; do
  case "$arg" in
    --from=*) FROM="${arg#*=}" ;;
    --to=*) TO="${arg#*=}" ;;
    --table=*) TABLE="${arg#*=}" ;;
    --workers=*) WORKERS="${arg#*=}" ;;
    --batch=*) BATCH="${arg#*=}" ;;
    --es=*) ES="${arg#*=}" ;;
    --jdbc-url=*) JDBC_URL="${arg#*=}" ;;
    --jdbc-user=*) JDBC_USER="${arg#*=}" ;;
    --jdbc-password=*) JDBC_PASSWORD="${arg#*=}" ;;
    --schema=*) SCHEMA="${arg#*=}" ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "未知参数: $arg" >&2; exit 2 ;;
  esac
done

[[ -n "${FROM}" && -n "${TO}" ]] || { echo "必须给 --from 与 --to（左闭右开）" >&2; exit 2; }
[[ -f "${JAR}" ]] || { echo "缺少 ${JAR}，先 mvn -DskipTests package" >&2; exit 2; }
command -v "${JAVA_BIN}" >/dev/null 2>&1 || { echo "找不到 java: ${JAVA_BIN}" >&2; exit 2; }

TOTAL_DAYS=$(( ( $(date -d "${TO}" +%s) - $(date -d "${FROM}" +%s) ) / 86400 ))
[[ "${TOTAL_DAYS}" -gt 0 ]] || { echo "时间窗为空: ${FROM} → ${TO}" >&2; exit 2; }
if [[ "${WORKERS}" -gt "${TOTAL_DAYS}" ]]; then WORKERS="${TOTAL_DAYS}"; fi

mkdir -p "${OUT_DIR}"
echo "[parallel] ${TABLE} ${FROM} → ${TO}（${TOTAL_DAYS} 天，${WORKERS} 并发，batch=${BATCH}）"

# 均分连续天片：worker i 拿 [FROM+i*len, FROM+(i+1)*len)，余数给最后一片
BASE=$(( TOTAL_DAYS / WORKERS ))
REM=$(( TOTAL_DAYS % WORKERS ))
PIDS=()
LOGS=()
START_TS=$(date +%s)
for i in $(seq 0 $((WORKERS-1))); do
  LEN=${BASE}
  if [[ "${i}" -eq $((WORKERS-1)) ]]; then LEN=$((BASE+REM)); fi
  START=$(date -d "${FROM} + $((i*BASE)) days" +%F)
  END=$(date -d "${START} + ${LEN} days" +%F)
  LOG="${OUT_DIR}/worker-${i}.log"
  LOGS+=("${LOG}")
  echo "[parallel] worker-${i}: ${START} → ${END}（${LEN} 天）"
  "${JAVA_BIN}" -Xmx"${WORKER_HEAP:-1200m}" -cp "${JAR}" com.ruoyi.flink.tools.ToolCli es-backfill \
    --es="${ES}" --jdbc-url="${JDBC_URL}" --jdbc-user="${JDBC_USER}" \
    --jdbc-password="${JDBC_PASSWORD}" --schema="${SCHEMA}" \
    --table="${TABLE}" --from="${START}" --to="${END}" --batch="${BATCH}" \
    --error-file="${OUT_DIR}/errors-${i}.ndjson" > "${LOG}" 2>&1 &
  PIDS+=($!)
done

START_TS=$(date +%s)
FAIL=0
for idx in "${!PIDS[@]}"; do
  if ! wait "${PIDS[$idx]}"; then
    echo "[parallel] worker-${idx} 失败，日志: ${LOGS[$idx]}" >&2
    FAIL=1
  fi
done
END_TS=$(date +%s)
ELAPSED=$((END_TS-START_TS))

ROWS=0
ERRORS=0
for LOG in "${LOGS[@]}"; do
  R=$(grep -oE '回灌完成：rows=[0-9]+' "${LOG}" | tail -1 | grep -oE '[0-9]+' || echo 0)
  E=$(grep -oE 'errors=[0-9]+' "${LOG}" | tail -1 | grep -oE '[0-9]+' || echo 0)
  ROWS=$((ROWS+R))
  ERRORS=$((ERRORS+E))
done

RATE=0
if [[ "${ELAPSED}" -gt 0 ]]; then RATE=$((ROWS/ELAPSED)); fi
echo "----------------------------------------"
echo "[parallel] rows=${ROWS} errors=${ERRORS} elapsed=${ELAPSED}s rate=${RATE} docs/s"
echo "[parallel] 日志目录: ${OUT_DIR}"
[[ "${FAIL}" -eq 0 && "${ERRORS}" -eq 0 ]] || exit 2

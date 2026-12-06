#!/usr/bin/env bash
# ============================================================================
# API 端到端契约测试（三表列表 / 轨迹 / 统计 / 导出）。
#
# 前置：
#   - pro-business-api 已启动（默认 http://127.0.0.1:9902）
#   - PG 有数据；ES 已回填（ES 路径用例需要 TRAFFIC_QUERY_ENGINE=es）
#
# 用法：
#   ./scripts/api-e2e.sh --base-url=http://127.0.0.1:9902
#   ./scripts/api-e2e.sh --quick          # 只跑核心 6 个用例
#
# 产物：docs/flink/evidence/<stamp>-api-e2e/{responses/,summary.json,run.log}
# ============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE_URL="http://127.0.0.1:9902"
QUICK=0
for arg in "$@"; do
  case "$arg" in
    --base-url=*) BASE_URL="${arg#*=}" ;;
    --quick) QUICK=1 ;;
  esac
done

STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="${OUT:-${ROOT}/../docs/flink/evidence/${STAMP}-api-e2e}"
mkdir -p "${OUT}/responses"
export PGPASSWORD="${PGPASSWORD:-gaussdb}"
PSQL=(psql -h "${PGHOST:-127.0.0.1}" -p "${PGPORT:-5432}" -U "${PGUSER:-gaussdb}" -d "${PGDATABASE:-ruoyi}" -At -F'|')
SCHEMA="${PGSCHEMA:-jl_data01}"

pass=0; fail=0
declare -a FAILED

record() { echo "$1|$2|$3" | tee -a "${OUT}/run.log"; }
ok()   { pass=$((pass+1)); record "PASS" "$1" "$2"; }
bad()  { fail=$((fail+1)); FAILED+=("$1"); record "FAIL" "$1" "$2"; }

# 取真实数据作为查询输入（避免「0 行 0 ms」的假通过）
MAXDAY="$("${PSQL[@]}" -c "SELECT max(snapshottime)::date FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode")"
PLATE="$("${PSQL[@]}" -c "SELECT platenumber FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE snapshottime >= '${MAXDAY}'::date - 2 AND snapshottime < '${MAXDAY}'::date + 1 LIMIT 1")"
FEE_PLATE="$("${PSQL[@]}" -c "SELECT vehicleplate FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01 WHERE transtime >= '${MAXDAY}'::date - 2 AND transtime < '${MAXDAY}'::date + 1 LIMIT 1")"
TRAIL_PLATE="$("${PSQL[@]}" -c "SELECT envehicleid FROM ${SCHEMA}.zdata_trail_fitting WHERE extime >= '${MAXDAY}'::date - 5 AND extime < '${MAXDAY}'::date + 1 LIMIT 1")"
START="${MAXDAY} 00:00:00"
END="$(date -d "${MAXDAY} +1 day" +%Y-%m-%d) 00:00:00"
START7="$(date -d "${MAXDAY} -6 day" +%Y-%m-%d) 00:00:00"
START31="$(date -d "${MAXDAY} -30 day" +%Y-%m-%d) 00:00:00"

echo "[api-e2e] base=${BASE_URL} maxday=${MAXDAY} plate=${PLATE} fee=${FEE_PLATE} trail=${TRAIL_PLATE}" | tee "${OUT}/env.txt"

get() { # name url [jq_filter]
  local name="$1" url="$2" filter="${3:-.}"
  local file="${OUT}/responses/${name}.json"
  local code
  code="$(curl -sS -o "${file}" -w '%{http_code}' --max-time 120 "${url}" || echo 000)"
  echo "${code}" > "${OUT}/responses/${name}.http"
  echo "${code}"
}

# ---------- 1. 门架列表（精确车牌 + 1 天） ----------
url="${BASE_URL}/base/snapshotflow/list?pageNum=1&pageSize=10&applyTime1=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START}")&applyTime2=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")&platenumber=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${PLATE}")"
code="$(get snapshot_list "${url}")"
if [[ "${code}" == "200" ]] && jq -e '.code==200 and .total>0 and (.rows|length)>0' "${OUT}/responses/snapshot_list.json" >/dev/null 2>&1; then
  dbcnt="$("${PSQL[@]}" -c "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE platenumber='${PLATE}' AND snapshottime >= '${START}' AND snapshottime < '${END}'")"
  total="$(jq -r '.total' "${OUT}/responses/snapshot_list.json")"
  if [[ "${total}" == "${dbcnt}" ]]; then ok "snapshot_list" "total=${total}=db"; else bad "snapshot_list" "total=${total} db=${dbcnt}"; fi
  jq -e '.rows[0] | has("platenumber") and has("snapshottime") and has("gantryname")' "${OUT}/responses/snapshot_list.json" >/dev/null \
    && ok "snapshot_fields" "required fields present" || bad "snapshot_fields" "missing fields"
else
  bad "snapshot_list" "http=${code} body=$(head -c 300 "${OUT}/responses/snapshot_list.json" 2>/dev/null)"
fi

# ---------- 2. 收费列表 ----------
url="${BASE_URL}/base/feerecords/list?pageNum=1&pageSize=10&applyTime1=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START}")&applyTime2=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")&vehicleplate=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${FEE_PLATE}")"
code="$(get fee_list "${url}")"
if [[ "${code}" == "200" ]] && jq -e '.code==200 and .total>0 and (.rows|length)>0' "${OUT}/responses/fee_list.json" >/dev/null 2>&1; then
  ok "fee_list" "total=$(jq -r '.total' "${OUT}/responses/fee_list.json")"
else
  bad "fee_list" "http=${code} body=$(head -c 300 "${OUT}/responses/fee_list.json" 2>/dev/null)"
fi

# ---------- 3. 轨迹查询（legacy / ES 自适应） ----------
url="${BASE_URL}/carTrackQueryByCarNo?pageNum=1&pageSize=10&carNo=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${TRAIL_PLATE}")&applyTime1=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START31}")&applyTime2=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")"
code="$(get trail_query "${url}")"
if [[ "${code}" == "200" ]] && jq -e '.code==200 and .total>0 and (.rows|length)>0' "${OUT}/responses/trail_query.json" >/dev/null 2>&1; then
  ok "trail_query" "total=$(jq -r '.total' "${OUT}/responses/trail_query.json")"
  # 轨迹点必须非空（地图渲染前提）
  if jq -e '[.rows[] | select((.trailPoints // "") == "")] | length == 0' "${OUT}/responses/trail_query.json" >/dev/null; then
    ok "trail_points" "all rows have trailPoints"
  else
    bad "trail_points" "some rows have empty trailPoints"
  fi
else
  bad "trail_query" "http=${code} body=$(head -c 300 "${OUT}/responses/trail_query.json" 2>/dev/null)"
fi

# ---------- 4. 时间范围纯时间查询（无车牌） ----------
url="${BASE_URL}/base/snapshotflow/list?pageNum=1&pageSize=10&applyTime1=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START7}")&applyTime2=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")"
code="$(get snapshot_time_only "${url}")"
if [[ "${code}" == "200" ]] && jq -e '.code==200 and .total>0' "${OUT}/responses/snapshot_time_only.json" >/dev/null 2>&1; then
  ok "snapshot_time_only" "total=$(jq -r '.total' "${OUT}/responses/snapshot_time_only.json")"
else
  bad "snapshot_time_only" "http=${code} body=$(head -c 300 "${OUT}/responses/snapshot_time_only.json" 2>/dev/null)"
fi

if [[ "${QUICK}" == "1" ]]; then
  echo "[api-e2e] quick mode, skip ES/export/stats" | tee -a "${OUT}/run.log"
else
  # ---------- 5. V3 ES 路径：车牌模糊 ----------
  url="${BASE_URL}/api/v1/large/snapshot?startTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START7}")&endTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")&pageNum=1&pageSize=10&fuzzyFields%5Bplatenumber%5D=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${PLATE:2:4}")"
  code="$(get es_snapshot_fuzzy "${url}")"
  if [[ "${code}" == "200" ]] && jq -e '.code==200 and .total>0' "${OUT}/responses/es_snapshot_fuzzy.json" >/dev/null 2>&1; then
    ok "es_snapshot_fuzzy" "total=$(jq -r '.total' "${OUT}/responses/es_snapshot_fuzzy.json")"
  else
    bad "es_snapshot_fuzzy" "http=${code} body=$(head -c 300 "${OUT}/responses/es_snapshot_fuzzy.json" 2>/dev/null)"
  fi

  # ---------- 6. V3 ES 路径：轨迹查询 ----------
  url="${BASE_URL}/api/v1/large/carTrackQueryByCarNo?carNo=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${TRAIL_PLATE}")&startTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START31}")&endTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")&pageNum=1&pageSize=10"
  code="$(get es_trail_query "${url}")"
  if [[ "${code}" == "200" ]] && jq -e '.code==200 and .total>0' "${OUT}/responses/es_trail_query.json" >/dev/null 2>&1; then
    ok "es_trail_query" "total=$(jq -r '.total' "${OUT}/responses/es_trail_query.json")"
  else
    bad "es_trail_query" "http=${code} body=$(head -c 300 "${OUT}/responses/es_trail_query.json" 2>/dev/null)"
  fi

  # ---------- 7. 统计 ----------
  url="${BASE_URL}/api/v1/large/stats/group?type=snapshot&startTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START7}")&endTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")&field=orgname&limit=10"
  code="$(get stats_group "${url}")"
  if [[ "${code}" == "200" ]] && jq -e '.code==200' "${OUT}/responses/stats_group.json" >/dev/null 2>&1; then
    ok "stats_group" "buckets=$(jq -r '.data|length // .rows|length // 0' "${OUT}/responses/stats_group.json" 2>/dev/null || echo 0)"
  else
    bad "stats_group" "http=${code} body=$(head -c 300 "${OUT}/responses/stats_group.json" 2>/dev/null)"
  fi

  # ---------- 8. 导出（V3 display，ES PIT） ----------
  body='{"fuzzyFields":{"platenumber":"'"${PLATE}"'"}}'
  resp="$(curl -sS --max-time 60 -X POST "${BASE_URL}/api/v1/large/export/submit?type=snapshot&mode=display&startTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START}")&endTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")" -H 'Content-Type: application/json' -d "${body}" || true)"
  echo "${resp}" > "${OUT}/responses/export_submit.json"
  task="$(echo "${resp}" | jq -r '.taskId // empty' 2>/dev/null || true)"
  if [[ -n "${task}" ]]; then
    status=""; exported=0
    for i in $(seq 1 30); do
      st="$(curl -sS --max-time 30 "${BASE_URL}/api/v1/large/export/status/${task}" || true)"
      echo "${st}" > "${OUT}/responses/export_status_${i}.json"
      status="$(echo "${st}" | jq -r '.status // empty')"
      exported="$(echo "${st}" | jq -r '.totalExported // 0')"
      [[ "${status}" == "done" || "${status}" == "failed" ]] && break
      sleep 1
    done
    if [[ "${status}" == "done" ]]; then
      curl -sS --max-time 60 -o "${OUT}/responses/export_${task}.csv.gz" "${BASE_URL}/api/v1/large/export/download/${task}"
      rows="$(gzip -dc "${OUT}/responses/export_${task}.csv.gz" 2>/dev/null | wc -l || echo 0)"
      if [[ "${rows}" -gt 1 ]]; then ok "export_display" "task=${task} rows=${rows}"; else bad "export_display" "empty file rows=${rows}"; fi
    else
      bad "export_display" "status=${status} exported=${exported}"
    fi
  else
    bad "export_submit" "resp=$(head -c 300 <<<"${resp}")"
  fi
fi

python3 - "${OUT}" "${pass}" "${fail}" "${FAILED[@]}" <<'PY'
import json, sys
out, passed, failed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
failed_cases = sys.argv[4:]
summary = {"passed": passed, "failed": failed, "failed_cases": failed_cases}
open(out + "/summary.json", "w", encoding="utf-8").write(json.dumps(summary, ensure_ascii=False, indent=2))
print(json.dumps(summary, ensure_ascii=False))
PY

echo "[api-e2e] evidence: ${OUT}"
[[ ${fail} -eq 0 ]]

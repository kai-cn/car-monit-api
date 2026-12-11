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
# 宿主机可能没有 psql 客户端：自动降级走 docker exec（与 verify-dataset.sh 同一策略）。
# PG_CONTAINER 可覆盖目标容器（默认 cmt-pg）；升级轮用 car-monit-pg19 / routechk2。
if command -v psql >/dev/null 2>&1; then
  PSQL=(psql -h "${PGHOST:-127.0.0.1}" -p "${PGPORT:-5432}" -U "${PGUSER:-gaussdb}" -d "${PGDATABASE:-ruoyi}" -At -F'|')
else
  PSQL=(docker exec "${PG_CONTAINER:-cmt-pg}" psql -U "${PGUSER:-gaussdb}" -d "${PGDATABASE:-ruoyi}" -At -F'|')
fi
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
# 注意：回填/实时链路只覆盖最近 2 天（MAXDAY-1 ~ MAXDAY），选牌窗口必须落在该范围，
# 否则会选中只有 PG 历史数据、ES 里 0 文档的车牌（如 12-02 的赣ITM1MZ）导致假失败
TRAIL_PLATE="$("${PSQL[@]}" -c "SELECT envehicleid FROM ${SCHEMA}.zdata_trail_fitting WHERE extime >= '${MAXDAY}'::date - 1 AND extime < '${MAXDAY}'::date + 1 LIMIT 1")"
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
# 注意：legacy list 在无车牌时会强制 flag=JiAnDong 数据权限过滤，bulk 数据无该标志必然 0 行，
# 因此「纯时间窗」用例也必须带车牌（业务设计如此，不是缺陷）。
# 注意：platenumber 只能传一次！重复 GET 参数会被 Spring 绑定成 "X,X"（逗号拼接），
# LIKE '%X,X%' 匹配不到任何行 → total=0 假失败（2026-12-07 e2e 实测缺陷）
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

# ---------- 3. 轨迹查询（legacy / ES 自适应，业务需求接口） ----------
# /base/sysutil/carTrackQueryByCarNo：ES 取轨迹元数据 + 回 GaussDB 批量补轨迹点
# （设计 §5.8.4）。TableDataInfo 契约：{code,msg,rows,total}；轨迹点在
# rows[].trailList（已解析为含 lon/lat 的点对象），tracks.trailPoints 是原始 JSON 串。
url="${BASE_URL}/base/sysutil/carTrackQueryByCarNo?carNo=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${TRAIL_PLATE}")&applyTime1=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START31}")&applyTime2=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")&pageNum=1&pageSize=10"
code="$(get trail_query "${url}")"
if [[ "${code}" == "200" ]] && jq -e '.code==200 and .total>0 and (.rows|length)>0' "${OUT}/responses/trail_query.json" >/dev/null 2>&1; then
  ok "trail_query" "total=$(jq -r '.total' "${OUT}/responses/trail_query.json")"
  # 地图渲染前提：每条轨迹必须有可绘制的点（trailList 非空）
  if jq -e '[.rows[] | select((.trailList // []) | length == 0)] | length == 0' "${OUT}/responses/trail_query.json" >/dev/null; then
    ok "trail_points" "all rows have trailList points ($(jq -r '[.rows[].trailList|length]|add' "${OUT}/responses/trail_query.json") pts)"
  else
    bad "trail_points" "some rows have empty trailList"
  fi
else
  bad "trail_query" "http=${code} body=$(head -c 300 "${OUT}/responses/trail_query.json" 2>/dev/null)"
fi

# ---------- 4. 时间范围查询（7 天窗口） ----------
# 业务设计：无车牌时强制 flag=JiAnDong 数据权限过滤（bulk 数据无该标志必然 0 行），
# 因此该用例必须带车牌，验证的是「7 天时间范围 + 车牌」的列表路径
url="${BASE_URL}/base/snapshotflow/list?pageNum=1&pageSize=10&applyTime1=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START7}")&applyTime2=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")&platenumber=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${PLATE}")"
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
  if [[ "${code}" == "200" ]] && jq -e '.code==200 and (.data|length)>0' "${OUT}/responses/es_snapshot_fuzzy.json" >/dev/null 2>&1; then
    ok "es_snapshot_fuzzy" "rows=$(jq -r '.data|length' "${OUT}/responses/es_snapshot_fuzzy.json")"
  else
    bad "es_snapshot_fuzzy" "http=${code} body=$(head -c 300 "${OUT}/responses/es_snapshot_fuzzy.json" 2>/dev/null)"
  fi

  # ---------- 6. V3 统一查询：轨迹（/api/v1/large，裸文档契约 data[]） ----------
  # 注意返回行的 envehicleid 必须等于请求 carNo——曾因 carNo 过滤键缺 fuzzyFields.
  # 前缀被 extractFuzzyStringFields 丢弃而返回任意车辆（2026-12-07 缺陷，已修复）
  url="${BASE_URL}/api/v1/large/carTrackQueryByCarNo?carNo=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${TRAIL_PLATE}")&startTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START31}")&endTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")&pageNum=1&pageSize=10"
  code="$(get es_trail_query "${url}")"
  # 车牌正确性断言：返回行必须属于请求车牌（防过滤失效回归）
  if [[ "${code}" == "200" ]] && jq -e --arg p "${TRAIL_PLATE}" '.code==200 and (.data|length)>0 and ([.data[].envehicleid] | all(. == $p))' "${OUT}/responses/es_trail_query.json" >/dev/null 2>&1; then
    ok "es_trail_query" "rows=$(jq -r '.data|length' "${OUT}/responses/es_trail_query.json")"
  else
    bad "es_trail_query" "http=${code} body=$(head -c 300 "${OUT}/responses/es_trail_query.json" 2>/dev/null)"
  fi

  # ---------- 7. 统计 ----------
  url="${BASE_URL}/api/v1/large/stats/group?type=snapshot&startTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${START7}")&endTime=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "${END}")&groupBy=orgname&topN=10"
  code="$(get stats_group "${url}")"
  # data 是 {维度值: count} 对象：至少要聚合出桶，0 桶说明聚合字段解析或时间窗有问题
  if [[ "${code}" == "200" ]] && jq -e '.code==200 and (.data|length)>0' "${OUT}/responses/stats_group.json" >/dev/null 2>&1; then
    ok "stats_group" "buckets=$(jq -r '.data|length' "${OUT}/responses/stats_group.json")"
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

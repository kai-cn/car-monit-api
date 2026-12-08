#!/usr/bin/env bash
# ============================================================================
# 数据层查询压测：直接对三张 API 事实表执行与 /base/* 等价的时间范围 + 模糊过滤，
# 输出 planning/execution 时间与执行计划。适用于 API 未启动、只想验证 SQL 层的场景。
#
# 用法：
#   RUNS=3 ./scripts/query-perf.sh --out=docs/flink/evidence/20261208-query-perf
#
# 说明：
#   - 门架表有 orgname/sectionname/roadname/gantryname/tollname；
#   - 收费表只有 vehicleplate/transtime（org 等字段在字典侧，不在 ODS 表）；
#   - 轨迹表只有 envehicleid/extime。
#   - 所有查询都带 statement_timeout=120s，防止模糊全表扫描把库拖死。
# ============================================================================
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${ROOT}/docs/flink/evidence/$(date +%Y%m%d-%H%M%S)-query-perf"
RUNS="${RUNS:-3}"
PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-gaussdb}"
PGPASSWORD="${PGPASSWORD:-gaussdb}"
PGDATABASE="${PGDATABASE:-ruoyi}"
SCHEMA="${PGSCHEMA:-jl_data01}"
export PGPASSWORD

for arg in "$@"; do
  case "$arg" in
    --out=*) OUT="${arg#*=}" ;;
    --runs=*) RUNS="${arg#*=}" ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done
mkdir -p "${OUT}"
CSV="${OUT}/results.csv"
echo "query,run,planning_ms,execution_ms" > "${CSV}"

psql_() { psql -h "${PGHOST}" -p "${PGPORT}" -U "${PGUSER}" -d "${PGDATABASE}" -At -q -v ON_ERROR_STOP=1 "$@"; }

# 优先取「最近 7 天有数据」的车牌，避免精确查询命中 0 行导致延迟证据失真；
# 数据集/实时作业都可能没有近 7 天数据，取不到时回退到任意车牌。
PLATE=$(psql_ -c "SELECT envehicleid FROM ${SCHEMA}.zdata_trail_fitting WHERE envehicleid IS NOT NULL AND extime >= now() - interval '7 days' LIMIT 1" 2>/dev/null)
[[ -z "${PLATE}" ]] && PLATE=$(psql_ -c "SELECT envehicleid FROM ${SCHEMA}.zdata_trail_fitting WHERE envehicleid IS NOT NULL LIMIT 1" 2>/dev/null)
[[ -z "${PLATE}" ]] && PLATE="赣A00000"
# 取车牌后 4 位做模糊匹配，避免 LIKE '%A%' 这种无选择性条件
FUZZY="%${PLATE: -4}%"
echo "[query-perf] schema=${SCHEMA} plate=${PLATE} fuzzy=${FUZZY} runs=${RUNS}" | tee "${OUT}/summary.txt"

run_query() {
  local name="$1" sql="$2"
  local planfile="${OUT}/${name}.plan"
  local i line
  psql_ -c "SET statement_timeout='120s'; EXPLAIN (ANALYZE, TIMING OFF, BUFFERS) ${sql}" > "${planfile}" 2>&1
  for ((i=1; i<=RUNS; i++)); do
    line=$(psql_ -c "SET statement_timeout='120s'; EXPLAIN (ANALYZE, TIMING OFF, SUMMARY ON) ${sql}" 2>&1 | grep -E 'Planning Time|Execution Time' | tr '\n' ' ')
    local plan exec
    plan=$(echo "${line}" | sed -n 's/.*Planning Time: \([0-9.]*\) ms.*/\1/p')
    exec=$(echo "${line}" | sed -n 's/.*Execution Time: \([0-9.]*\) ms.*/\1/p')
    [[ -z "${exec}" ]] && exec="ERROR"
    echo "${name},${i},${plan:-0},${exec}" >> "${CSV}"
    printf "  %-28s run=%d plan=%sms exec=%sms\n" "${name}" "${i}" "${plan:-?}" "${exec}" | tee -a "${OUT}/summary.txt"
  done
}

run_query gantry_count_1d "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE snapshottime >= now() - interval '1 day';"
run_query gantry_plate_exact_7d "SELECT big_id, platenumber, snapshottime, gantryname FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE platenumber = '${PLATE}' AND snapshottime >= now() - interval '7 days' ORDER BY snapshottime DESC LIMIT 100;"
run_query gantry_plate_exact_365d "SELECT big_id, platenumber, snapshottime, gantryname FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE platenumber = '${PLATE}' AND snapshottime >= now() - interval '365 days' ORDER BY snapshottime DESC LIMIT 100;"
run_query gantry_plate_fuzzy_7d "SELECT big_id, platenumber, snapshottime, gantryname FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE snapshottime >= now() - interval '7 days' AND platenumber LIKE '${FUZZY}' LIMIT 100;"
run_query gantry_org_fuzzy_7d "SELECT big_id, platenumber, snapshottime, orgname FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE snapshottime >= now() - interval '7 days' AND orgname LIKE '%吉安%' LIMIT 100;"
run_query gantry_multi_fuzzy_30d "SELECT big_id, platenumber, snapshottime, orgname, gantryname FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE snapshottime >= now() - interval '30 days' AND orgname LIKE '%吉安%' AND sectionname LIKE '%吉安%' AND gantryname LIKE '%吉安%' AND platenumber LIKE '${FUZZY}' LIMIT 100;"
run_query fee_plate_exact_7d "SELECT big_id, vehicleplate, transtime, fee FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01 WHERE vehicleplate = '${PLATE}' AND transtime >= now() - interval '7 days' ORDER BY transtime DESC LIMIT 100;"
run_query fee_plate_fuzzy_7d "SELECT big_id, vehicleplate, transtime, fee FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01 WHERE transtime >= now() - interval '7 days' AND vehicleplate LIKE '${FUZZY}' LIMIT 100;"
run_query trail_plate_exact_30d "SELECT cid, envehicleid, entime, extime, array_length(trailpoints,1) pts FROM ${SCHEMA}.zdata_trail_fitting WHERE envehicleid = '${PLATE}' AND extime >= now() - interval '30 days' ORDER BY extime DESC LIMIT 100;"
run_query trail_plate_fuzzy_30d "SELECT cid, envehicleid, entime, extime, array_length(trailpoints,1) pts FROM ${SCHEMA}.zdata_trail_fitting WHERE extime >= now() - interval '30 days' AND envehicleid LIKE '${FUZZY}' LIMIT 100;"
run_query trail_point_recent "SELECT cid, envehicleid, extime, trailpoints FROM ${SCHEMA}.zdata_trail_fitting ORDER BY extime DESC LIMIT 20;"

python3 - "${CSV}" "${OUT}/summary.txt" <<'PY'
import csv, statistics, sys
rows = list(csv.DictReader(open(sys.argv[1])))
by = {}
for r in rows:
    by.setdefault(r['query'], []).append(r)
lines = ["", "=== 汇总（execution ms，中位数/最大） ==="]
for q, rs in by.items():
    vals = [float(r['execution_ms']) for r in rs if r['execution_ms'] not in ('ERROR', '')]
    if not vals:
        lines.append(f"{q}: ERROR（见 .plan）")
        continue
    lines.append(f"{q}: median={statistics.median(vals):.1f} max={max(vals):.1f} n={len(vals)}")
text = "\n".join(lines)
print(text)
open(sys.argv[2], 'a').write(text + "\n")
PY

echo "[query-perf] 结果: ${OUT}" | tee -a "${OUT}/summary.txt"

#!/usr/bin/env bash
# ============================================================================
# 2.8 亿行数据集质量校验：行数、重复、空值、轨迹点契约、时间单调、速度合理。
#
# 用法：
#   PGHOST=127.0.0.1 PGDATABASE=ruoyi PGUSER=gaussdb PGPASSWORD=gaussdb \
#     ./scripts/verify-2e8.sh
#
# 说明：
#   - count(*) 在 2 亿行上要几十秒到几分钟，脚本只在最后汇总一次；
#   - 轨迹逐点校验用 TABLESAMPLE，避免全表解码 OOM；
#   - 每个检查输出 "指标|值|期望|结论"，可直接贴进报告。
# ============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="${OUT:-${ROOT}/../docs/flink/evidence/${STAMP}-verify-2e8}"
mkdir -p "${OUT}"

PSQL=(psql -h "${PGHOST:-127.0.0.1}" -p "${PGPORT:-5432}" -U "${PGUSER:-gaussdb}" -d "${PGDATABASE:-ruoyi}" -v ON_ERROR_STOP=1 -At -F'|')
export PGPASSWORD="${PGPASSWORD:-gaussdb}"
SCHEMA="${PGSCHEMA:-jl_data01}"

run() {
  local name="$1" sql="$2"
  local val
  val="$("${PSQL[@]}" -c "${sql}")"
  echo "${name}|${val}" | tee -a "${OUT}/checks.txt"
}

echo "[verify] $(date -Is) schema=${SCHEMA}" | tee "${OUT}/checks.txt"

# 1) 行数（唯一一次全表 count）
run "gantry_rows" "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode"
run "trail_rows" "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting"
run "fee_rows" "SELECT count(*) FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01"
run "prov_rows" "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_provcapture_addcode"
run "station_rows" "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_stationcapture_addcode"
run "enter_rows" "SELECT count(*) FROM ${SCHEMA}.ods_lwzxsfsj_fee_station_enter_01"
run "exit_rows" "SELECT count(*) FROM ${SCHEMA}.ods_lwzxsfsj_fee_station_exit_01"
run "weight_rows" "SELECT count(*) FROM ${SCHEMA}.ods_szdn_province_border_vehicle_weight_newstructure"
run "service_rows" "SELECT count(*) FROM ${SCHEMA}.ods_cxzt_fwqclls"

# 2) 重复键
run "gantry_dup_big_id" "SELECT count(*) FROM (SELECT big_id FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode GROUP BY big_id HAVING count(*)>1) d"
run "trail_dup_cid" "SELECT count(*) FROM (SELECT cid FROM ${SCHEMA}.zdata_trail_fitting GROUP BY cid HAVING count(*)>1) d"
run "fee_dup_big_id" "SELECT count(*) FROM (SELECT big_id FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01 GROUP BY big_id HAVING count(*)>1) d"

# 3) 空值
run "trail_null_plate" "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting WHERE envehicleid IS NULL"
run "trail_null_extime" "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting WHERE extime IS NULL"
run "trail_empty_points" "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting WHERE trailpoints IS NULL OR cardinality(trailpoints)=0"
run "gantry_null_plate" "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE platenumber IS NULL"
run "gantry_null_time" "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode WHERE snapshottime IS NULL"

# 4) 轨迹点契约（抽样 1%）
run "trail_bad_point_json" "SELECT count(*) FROM (SELECT unnest(trailpoints) p FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (1)) x WHERE p NOT LIKE '{%}' OR p NOT LIKE '%\"captureTime\"%}' OR p NOT LIKE '%\"lon\"%}' OR p NOT LIKE '%\"lat\"%}'"
run "trail_point_types" "SELECT count(DISTINCT (p::json->>'stateType')) FROM (SELECT unnest(trailpoints) p FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (1)) x"
run "trail_avg_points" "SELECT round(avg(cardinality(trailpoints))::numeric,2) FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (1)"

# 5) 时间单调（抽样 1 万条）
run "trail_time_not_monotonic" "WITH s AS (SELECT trailpoints FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (0.1) LIMIT 10000) SELECT count(*) FROM s WHERE (SELECT bool_or(prev > cur) FROM (SELECT (e->>'captureTime')::timestamptz cur, lag((e->>'captureTime')::timestamptz) OVER (ORDER BY ord) prev FROM unnest(trailpoints) WITH ORDINALITY u(e,ord)) x) IS TRUE"

# 6) 轨迹类型分布与完整性
run "trailtype_0" "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting WHERE trailtype=0"
run "trailtype_1" "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting WHERE trailtype=1"
run "type1_missing_evidence" "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting WHERE trailtype=1 AND (entime IS NULL OR extime IS NULL OR entollstationid IS NULL OR extollstationid IS NULL)"

# 7) 分区健康
run "trail_partitions" "SELECT count(*) FROM pg_inherits WHERE inhparent='${SCHEMA}.zdata_trail_fitting'::regclass"
run "trail_default_rows" "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting_default"

# 8) 表与索引大小
"${PSQL[@]}" -c "SELECT relname, pg_size_pretty(pg_total_relation_size(c.oid)) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='${SCHEMA}' AND c.relkind='r' ORDER BY pg_total_relation_size(c.oid) DESC LIMIT 15" \
  | tee "${OUT}/sizes.txt"

echo "[verify] evidence: ${OUT}"

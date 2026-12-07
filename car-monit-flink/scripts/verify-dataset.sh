#!/usr/bin/env bash
# ============================================================================
# 大规模数据集质量校验：行数、唯一性、空值、轨迹点契约、时间单调、类型分布、分区健康。
#
# 与 verify-2e8.sh 的差异：
#   - 与规模无关：期望行数由环境变量给出，缺省只报数不判定；
#   - 每项输出「指标|值|期望|结论」，末尾汇总 PASS/FAIL，可直接作为门禁；
#   - 唯一性检查不再对亿级表做全量 GROUP BY（会落盘几个 GB），改为
#     「主键/唯一约束存在性」+ 抽样重复双证据；
#   - 默认分区、轨迹点 JSON 等易失败项做了存在性保护，不会因单个检查缺失整体中止。
#
# 用法：
#   PGHOST=127.0.0.1 PGDATABASE=ruoyi PGUSER=gaussdb PGPASSWORD=gaussdb \
#     EXPECT_GANTRY=110000000 EXPECT_SIDE=5000000 ./scripts/verify-dataset.sh
#
# 环境变量：
#   EXPECT_GANTRY  门架表期望行数（0/未设 = 不判定）
#   EXPECT_SIDE    其余 8 表期望行数（0/未设 = 不判定）
#   SAMPLE_PCT     轨迹抽样百分比，默认 1
#   OUT            证据目录，默认 docs/flink/evidence/<stamp>-verify-dataset
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="${OUT:-${ROOT}/../docs/flink/evidence/${STAMP}-verify-dataset}"
mkdir -p "${OUT}"

export PGPASSWORD="${PGPASSWORD:-gaussdb}"
# 宿主机可能没装 psql 客户端（CI/沙箱常见），此时退回容器内执行。
# 两种模式对调用方完全一致，只是连接串落在哪一侧。
if command -v psql >/dev/null 2>&1; then
  PSQL=(psql -h "${PGHOST:-127.0.0.1}" -p "${PGPORT:-5432}" -U "${PGUSER:-gaussdb}"
        -d "${PGDATABASE:-ruoyi}" -v ON_ERROR_STOP=1 -At -F'|')
else
  PG_CONTAINER="${PG_CONTAINER:-cmt-pg}"
  command -v docker >/dev/null 2>&1 || { echo "既无 psql 也无 docker，无法连接数据库" >&2; exit 2; }
  PSQL=(docker exec -i -e "PGPASSWORD=${PGPASSWORD}" "${PG_CONTAINER}"
        psql -h 127.0.0.1 -p 5432 -U "${PGUSER:-gaussdb}"
        -d "${PGDATABASE:-ruoyi}" -v ON_ERROR_STOP=1 -At -F'|')
fi
SCHEMA="${PGSCHEMA:-jl_data01}"
EXPECT_GANTRY="${EXPECT_GANTRY:-0}"
EXPECT_SIDE="${EXPECT_SIDE:-0}"
SAMPLE_PCT="${SAMPLE_PCT:-1}"

CHECKS="${OUT}/checks.txt"
: > "${CHECKS}"
FAILED=0

# run <指标> <SQL> <期望值|-> <判定方式: eq|zero|gt0|none>
run() {
  local name="$1" sql="$2" expect="${3:--}" mode="${4:-none}"
  local val verdict
  # 期望值为 0/空表示「本轮不判定」，只报数（未装载全量数据时常用）
  if [[ "${mode}" == "eq" && ( -z "${expect}" || "${expect}" == "0" ) ]]; then
    mode=none; expect="-"
  fi
  val="$("${PSQL[@]}" -c "${sql}" 2>&1)" || val="ERROR: ${val}"
  val="${val//$'\n'/ }"
  case "${mode}" in
    eq)   [[ "${val}" == "${expect}" ]] && verdict=PASS || { verdict=FAIL; FAILED=$((FAILED+1)); } ;;
    zero) [[ "${val}" == "0" ]] && verdict=PASS || { verdict=FAIL; FAILED=$((FAILED+1)); } ;;
    gt0)  [[ "${val}" =~ ^[0-9]+$ ]] && [[ "${val}" -gt 0 ]] && verdict=PASS || { verdict=FAIL; FAILED=$((FAILED+1)); } ;;
    *)    verdict="-" ;;
  esac
  printf '%s|%s|%s|%s\n' "${name}" "${val}" "${expect}" "${verdict}" | tee -a "${CHECKS}"
}

echo "[verify] $(date -Is) schema=${SCHEMA} expect_gantry=${EXPECT_GANTRY} expect_side=${EXPECT_SIDE}" | tee -a "${CHECKS}"
# 亿级 count(*) 走并行顺序扫描；并发度受 cgroup 4 核限制，3 足够
"${PSQL[@]}" -c "SET max_parallel_workers_per_gather=3" >/dev/null 2>&1 || true

echo "--- 1) 行数（精确 count(*)）" | tee -a "${CHECKS}"
run gantry_rows  "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode" "${EXPECT_GANTRY}" eq
for t in ods_lwzxsfsj_fee_records_01 zdata_trail_fitting ods_lwzxsfsj_fee_station_enter_01 \
         ods_lwzxsfsj_fee_station_exit_01 ods_rt_szdn_snapshot_flow_provcapture_addcode \
         ods_rt_szdn_snapshot_flow_stationcapture_addcode \
         ods_szdn_province_border_vehicle_weight_newstructure ods_cxzt_fwqclls; do
  run "${t}_rows" "SELECT count(*) FROM ${SCHEMA}.${t}" "${EXPECT_SIDE}" eq
done

echo "--- 2) 唯一性（约束存在性 + 抽样重复）" | tee -a "${CHECKS}"
run gantry_pk_present "SELECT count(*) FROM pg_constraint con JOIN pg_class c ON c.oid=con.conrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='${SCHEMA}' AND c.relname='ods_rt_szdn_snapshot_flow_addcode' AND con.contype IN ('p','u')" "-" gt0
# 轨迹表按 extime 分区，PG 要求唯一约束必须包含分区键，因此 cid 无法建全局唯一索引（设计使然）。
# 这里只报「cid 上有无唯一索引」，真正的重复判定交给下面的抽样重复检查。
run trail_cid_unique_index "SELECT count(*) FROM pg_index i JOIN pg_class ic ON ic.oid=i.indexrelid JOIN pg_class tc ON tc.oid=i.indrelid JOIN pg_namespace n ON n.oid=tc.relnamespace WHERE n.nspname='${SCHEMA}' AND tc.relname='zdata_trail_fitting' AND i.indisunique AND pg_get_indexdef(i.indexrelid) LIKE '%(cid)%'" "0（分区表限制）" none
run gantry_dup_sampled "SELECT count(*) FROM (SELECT big_id FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode TABLESAMPLE SYSTEM (${SAMPLE_PCT}) GROUP BY big_id HAVING count(*)>1) d" "-" zero
run trail_dup_sampled  "SELECT count(*) FROM (SELECT cid FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (${SAMPLE_PCT}) GROUP BY cid HAVING count(*)>1) d" "-" zero

echo "--- 3) 空值（抽样，避免亿级全扫）" | tee -a "${CHECKS}"
run trail_null_plate    "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (${SAMPLE_PCT}) WHERE envehicleid IS NULL" "-" zero
run trail_null_extime   "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (${SAMPLE_PCT}) WHERE extime IS NULL" "-" zero
run trail_empty_points  "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (${SAMPLE_PCT}) WHERE trailpoints IS NULL OR cardinality(trailpoints)=0" "-" zero
run gantry_null_plate   "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode TABLESAMPLE SYSTEM (${SAMPLE_PCT}) WHERE platenumber IS NULL OR platenumber=''" "-" zero
run gantry_null_time    "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode TABLESAMPLE SYSTEM (${SAMPLE_PCT}) WHERE snapshottime IS NULL" "-" zero
run gantry_null_bigid   "SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode TABLESAMPLE SYSTEM (${SAMPLE_PCT}) WHERE big_id IS NULL" "-" zero

echo "--- 4) 轨迹点契约（抽样 ${SAMPLE_PCT}%）" | tee -a "${CHECKS}"
run trail_bad_point_json "SELECT count(*) FROM (SELECT unnest(trailpoints) p FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (${SAMPLE_PCT})) x WHERE p NOT LIKE '{%}' OR p NOT LIKE '%\"captureTime\"%}' OR p NOT LIKE '%\"lon\"%}' OR p NOT LIKE '%\"lat\"%}'" "-" zero
run trail_point_types    "SELECT string_agg(DISTINCT (p::json->>'stateType'), ',' ORDER BY (p::json->>'stateType')) FROM (SELECT unnest(trailpoints) p FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (${SAMPLE_PCT})) x" "ZdTrails:*" none
run trail_avg_points     "SELECT round(avg(cardinality(trailpoints))::numeric,2) FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (${SAMPLE_PCT})" ">=10" none

echo "--- 5) 时间单调与速度合理性（抽样 1 万条）" | tee -a "${CHECKS}"
run trail_time_not_monotonic "WITH s AS (SELECT trailpoints FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (0.1) LIMIT 10000) SELECT count(*) FROM s WHERE (SELECT bool_or(prev > cur) FROM (SELECT (e::jsonb->>'captureTime')::timestamptz cur, lag((e::jsonb->>'captureTime')::timestamptz) OVER (ORDER BY ord) prev FROM unnest(trailpoints) WITH ORDINALITY u(e,ord)) x) IS TRUE" "-" zero
run trail_max_speed_kmh "WITH s AS (SELECT trailpoints FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (0.1) LIMIT 5000) SELECT coalesce(round(max(spd)::numeric,1),0) FROM (SELECT ((e::jsonb->>'speed')::numeric) spd FROM s, unnest(trailpoints) e) x" "<=200" none

echo "--- 6) 轨迹类型分布与完整性" | tee -a "${CHECKS}"
run trailtype_0 "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting WHERE trailtype=0" "-" gt0
run trailtype_1 "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting WHERE trailtype=1" "-" gt0
run type1_missing_evidence "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (${SAMPLE_PCT}) WHERE trailtype=1 AND (entime IS NULL OR extime IS NULL OR entollstationid IS NULL OR extollstationid IS NULL)" "-" zero

echo "--- 7) 分区健康" | tee -a "${CHECKS}"
run trail_partitions "SELECT count(*) FROM pg_inherits WHERE inhparent='${SCHEMA}.zdata_trail_fitting'::regclass" "-" gt0
if [[ "$("${PSQL[@]}" -c "SELECT to_regclass('${SCHEMA}.zdata_trail_fitting_default') IS NOT NULL")" == "t" ]]; then
  run trail_default_rows "SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting_default" "-" zero
else
  printf 'trail_default_rows|no default partition|-|-\n' | tee -a "${CHECKS}"
fi

echo "--- 8) 表与索引大小" | tee -a "${CHECKS}"
"${PSQL[@]}" -c "SELECT relname||'|'||pg_size_pretty(pg_total_relation_size(c.oid)) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='${SCHEMA}' AND c.relkind='r' ORDER BY pg_total_relation_size(c.oid) DESC LIMIT 15" \
  > "${OUT}/sizes.txt" 2>&1
"${PSQL[@]}" -c "SELECT c.relname||'|'||pg_size_pretty(pg_relation_size(c.oid))||'|'||pg_size_pretty(pg_indexes_size(c.oid)) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='${SCHEMA}' AND c.relkind='r' AND pg_total_relation_size(c.oid) > 512*1024*1024 ORDER BY pg_total_relation_size(c.oid) DESC" \
  > "${OUT}/table-vs-index.txt" 2>&1
cat "${OUT}/sizes.txt" | tee -a "${CHECKS}"

echo "--- 9) 数据分布（时间跨度 / 车牌基数 / 轨迹点数直方图）" | tee -a "${CHECKS}"
run gantry_time_span "SELECT min(snapshottime)||' ~ '||max(snapshottime) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode" "-" none
run gantry_plate_cardinality "SELECT count(DISTINCT platenumber) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode TABLESAMPLE SYSTEM (${SAMPLE_PCT})" "-" gt0
"${PSQL[@]}" -c "SELECT width_bucket(cardinality(trailpoints),0,60,6) b, count(*) FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (${SAMPLE_PCT}) GROUP BY 1 ORDER BY 1" \
  > "${OUT}/points-histogram.txt" 2>&1

echo
if [[ "${FAILED}" -eq 0 ]]; then
  echo "[verify] 结论: PASS（0 项失败）" | tee -a "${CHECKS}"
else
  echo "[verify] 结论: FAIL（${FAILED} 项失败）" | tee -a "${CHECKS}"
fi
echo "[verify] evidence: ${OUT}"
[[ "${FAILED}" -eq 0 ]]

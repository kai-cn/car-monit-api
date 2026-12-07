#!/usr/bin/env bash
# ============================================================================
# 2 亿级 SQL 基线（EXPLAIN ANALYZE）：精确/模糊/纯时间/分区裁剪/深分页。
#
# 用法：
#   PGHOST=127.0.0.1 PGDATABASE=ruoyi PGUSER=gaussdb PGPASSWORD=gaussdb \
#     ./scripts/perf-sql-2e8.sh
#
# 产物：docs/flink/evidence/<stamp>-sql-baseline/{queries.sql,results.txt}
# 说明：结果只代表「8 GiB cgroup + 单盘 + PG15」；用于判断是否退化/是否命中索引。
# ============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="${OUT:-${ROOT}/../docs/flink/evidence/${STAMP}-sql-baseline}"
mkdir -p "${OUT}"
export PGPASSWORD="${PGPASSWORD:-gaussdb}"
PSQL=(psql -h "${PGHOST:-127.0.0.1}" -p "${PGPORT:-5432}" -U "${PGUSER:-gaussdb}" -d "${PGDATABASE:-ruoyi}" -v ON_ERROR_STOP=1)
SCHEMA="${PGSCHEMA:-jl_data01}"

# 取一块真实车牌与一个真实门架编码，避免用不存在的值导致「0 行 0 ms」的假结论
PLATE="$("${PSQL[@]}" -At -c "SELECT platenumber FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode TABLESAMPLE SYSTEM (0.0001) LIMIT 1")"
ORG="$("${PSQL[@]}" -At -c "SELECT orgname FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode TABLESAMPLE SYSTEM (0.001) LIMIT 1")"
TRAIL_PLATE="$("${PSQL[@]}" -At -c "SELECT envehicleid FROM ${SCHEMA}.zdata_trail_fitting TABLESAMPLE SYSTEM (0.01) LIMIT 1")"
MAXDAY="$("${PSQL[@]}" -At -c "SELECT max(snapshottime)::date FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode")"

echo "[perf] plate=${PLATE} org=${ORG} trail_plate=${TRAIL_PLATE} maxday=${MAXDAY}" | tee "${OUT}/env.txt"

cat > "${OUT}/queries.sql" <<SQL
-- Q1 门架：精确车牌 + 1 天
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
 WHERE platenumber = '${PLATE}' AND snapshottime >= '${MAXDAY}'::date - 1 AND snapshottime < '${MAXDAY}'::date + 1;

-- Q2 门架：精确车牌 + 365 天
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
 WHERE platenumber = '${PLATE}' AND snapshottime >= '${MAXDAY}'::date - 365 AND snapshottime < '${MAXDAY}'::date + 1;

-- Q3 门架：纯时间 7 天 count(*)
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
 WHERE snapshottime >= '${MAXDAY}'::date - 7 AND snapshottime < '${MAXDAY}'::date + 1;

-- Q4 门架：车牌模糊 + 1 天（应证明事实表全模糊不可用）
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
 WHERE platenumber LIKE '%${PLATE:2:3}%' AND snapshottime >= '${MAXDAY}'::date - 1 AND snapshottime < '${MAXDAY}'::date + 1;

-- Q5 门架：orgname 模糊 + 1 天
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
 WHERE orgname LIKE '%${ORG}%' AND snapshottime >= '${MAXDAY}'::date - 1 AND snapshottime < '${MAXDAY}'::date + 1;

-- Q6 收费：精确车牌 + 31 天
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01
 WHERE vehicleplate = '${PLATE}' AND transtime >= '${MAXDAY}'::date - 31 AND transtime < '${MAXDAY}'::date + 1;

-- Q7 轨迹：精确车牌 + 31 天
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.zdata_trail_fitting
 WHERE envehicleid = '${TRAIL_PLATE}' AND extime >= '${MAXDAY}'::date - 31 AND extime < '${MAXDAY}'::date + 1;

-- Q8 轨迹：trailtype=0 + 31 天
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting
 WHERE trailtype = 0 AND extime >= '${MAXDAY}'::date - 31 AND extime < '${MAXDAY}'::date + 1;

-- Q9 深分页：offset 10000
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
 WHERE snapshottime >= '${MAXDAY}'::date - 1 AND snapshottime < '${MAXDAY}'::date + 1
 ORDER BY snapshottime DESC LIMIT 20 OFFSET 10000;
SQL

echo "[perf] running..." | tee -a "${OUT}/results.txt"
while IFS= read -r line; do
  case "$line" in
    --\ Q*)
      echo "" | tee -a "${OUT}/results.txt"
      echo "$line" | tee -a "${OUT}/results.txt"
      ;;
  esac
done < "${OUT}/queries.sql"

# 逐条执行，保留完整计划
"${PSQL[@]}" -f "${OUT}/queries.sql" 2>&1 | tee -a "${OUT}/results.txt"

echo "[perf] evidence: ${OUT}"

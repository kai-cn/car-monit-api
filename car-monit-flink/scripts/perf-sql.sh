#!/usr/bin/env bash
# ============================================================================
# 数据库侧查询性能基线（不经过 API，直接量 SQL 与执行计划）
#
# 目的：
#   1) 在千万级真实分布数据上验证「时间范围 + 车牌」索引是否被使用；
#   2) 量化 LIKE '%x%' 在事实表上的代价，作为「模糊查询必须走 ES」的证据；
#   3) 验证 zdata_trail_fitting 日分区裁剪是否生效；
#   4) 覆盖 API 的三种真实查询形态（门架流水 / 收费流水 / 历史轨迹）与
#      trailtype=0（跨省全程屏蔽）分支；
#   5) 为 8 亿级容量评估提供可复现的测量方法（不是拍脑袋的 QPS）。
#
# 用法：
#   ./scripts/perf-sql.sh --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi' \
#     --jdbc-user=gaussdb --jdbc-password=gaussdb
# 输出：target/perf-sql/<timestamp>/{00..09}-*.txt + summary.txt
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
JAR="${MODULE_DIR}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
JDBC_URL="jdbc:postgresql://127.0.0.1:5432/ruoyi"
JDBC_USER="gaussdb"
JDBC_PASSWORD="gaussdb"
SCHEMA="jl_data01"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="${MODULE_DIR}/target/perf-sql/${STAMP}"

for arg in "$@"; do
  case "$arg" in
    --jdbc-url=*) JDBC_URL="${arg#*=}" ;;
    --jdbc-user=*) JDBC_USER="${arg#*=}" ;;
    --jdbc-password=*) JDBC_PASSWORD="${arg#*=}" ;;
    --schema=*) SCHEMA="${arg#*=}" ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done
mkdir -p "${OUT_DIR}"

if [[ -z "${JAVA_HOME:-}" ]]; then
  for candidate in /usr/lib/jvm/java-11-openjdk-amd64 /usr/lib/jvm/java-8-openjdk-amd64; do
    [[ -x "${candidate}/bin/java" ]] && export JAVA_HOME="${candidate}" && break
  done
fi
export PATH="${JAVA_HOME:-}/bin:${PATH}"

# 统一用 SqlRunner 执行，避免依赖本机 psql
run_sql() {
  local name="$1" sql="$2"
  echo "==> ${name}"
  java -Xmx512m -jar "${JAR}" sql \
    --jdbc-url="${JDBC_URL}" --jdbc-user="${JDBC_USER}" --jdbc-password="${JDBC_PASSWORD}" \
    --sql="${sql}" 2>&1 | tee "${OUT_DIR}/${name}.txt"
}

query_value() {
  # SqlRunner 输出格式：第 1 行是表头，第 2 行起是数据；先滤掉 JVM 警告行
  java -jar "${JAR}" sql --jdbc-url="${JDBC_URL}" --jdbc-user="${JDBC_USER}" \
    --jdbc-password="${JDBC_PASSWORD}" --sql="$1" 2>/dev/null \
    | grep -v '^WARNING' | sed -n '2p' | tr -d '[:space:]'
}

# 取一个「最近一天内真实存在」的车牌：用 max(snapshottime) 定位最新数据时刻，
# 避免用 LIMIT 1 拿到一个月前的车牌导致计划走空、结论失真。
PLATE=$(query_value "
SELECT platenumber FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
WHERE snapshottime >= (SELECT max(snapshottime) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode) - interval '2 hour'
LIMIT 1")
PLATE=${PLATE:-赣A00001}
# 收费流水的 vehicleplate 在现网样本里带颜色后缀（赣A011U2_0），
# 用车牌前缀匹配前必须先取车牌主体，否则会扫完整个时间窗却 0 行命中。
FEE_PLATE=$(query_value "
SELECT split_part(vehicleplate, '_', 1) FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01
WHERE transtime >= (SELECT max(transtime) FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01) - interval '2 hour'
LIMIT 1")
FEE_PLATE=${FEE_PLATE:-${PLATE}}
echo "样例车牌: 门架=${PLATE} 收费=${FEE_PLATE}" | tee "${OUT_DIR}/summary.txt"

run_sql "00-row-counts" "
SELECT 'gantry' t, count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
UNION ALL SELECT 'fee', count(*) FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01
UNION ALL SELECT 'trail', count(*) FROM ${SCHEMA}.zdata_trail_fitting;"

run_sql "01-gantry-plate-exact-1d" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
WHERE snapshottime >= now() - interval '1 day' AND platenumber = '${PLATE}'
ORDER BY snapshottime DESC LIMIT 20;"

run_sql "02-gantry-plate-like-1d" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
WHERE snapshottime >= now() - interval '1 day' AND platenumber LIKE '%${PLATE:1:3}%'
ORDER BY snapshottime DESC LIMIT 20;"

run_sql "03-gantry-time-only-7d" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
WHERE snapshottime >= now() - interval '7 day';"

run_sql "03b-gantry-time-only-7d-page1" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
WHERE snapshottime >= now() - interval '7 day'
ORDER BY snapshottime DESC LIMIT 20;"

# 一年窗口：用户真实查询范围的上限（8 亿级架构要扛住的就是这个）
run_sql "03c-gantry-plate-exact-365d" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
WHERE snapshottime >= now() - interval '365 day' AND platenumber = '${PLATE}'
ORDER BY snapshottime DESC LIMIT 20;"

run_sql "04-fee-plate-prefix-31d" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT * FROM ${SCHEMA}.ods_lwzxsfsj_fee_records_01
WHERE transtime >= now() - interval '31 day' AND vehicleplate LIKE '${FEE_PLATE}%'
ORDER BY transtime DESC LIMIT 20;"

run_sql "05-trail-plate-31d" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT cid, entime, extime, trailtype
FROM ${SCHEMA}.zdata_trail_fitting
WHERE extime >= now() - interval '31 day' AND envehicleid = '${PLATE}'
ORDER BY extime DESC LIMIT 20;"

run_sql "06-trail-partition-pruning" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT count(*) FROM ${SCHEMA}.zdata_trail_fitting
WHERE extime >= now() - interval '1 day';"

# 跨省全程屏蔽：现网 ksqcpb 查询的真实形态（trailtype=0 + 时间窗）
run_sql "07-trail-cross-province-31d" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT cid, envehicleid, entime, extime
FROM ${SCHEMA}.zdata_trail_fitting
WHERE extime >= now() - interval '31 day' AND trailtype = 0
ORDER BY extime DESC LIMIT 20;"

# 维度名称全模糊：API 通用查询参数 orgname，事实表上没有 ngram 索引。
# 用 count(*) 而不是 LIMIT 20——后者可能在前几行就命中，测不出真实代价。
run_sql "08-gantry-orgname-like-1d" "
EXPLAIN (ANALYZE, BUFFERS, TIMING) SELECT count(*) FROM ${SCHEMA}.ods_rt_szdn_snapshot_flow_addcode
WHERE snapshottime >= now() - interval '1 day' AND orgname LIKE '%吉安%';"

run_sql "09-trail-partition-list" "
SELECT child.relname AS partition, pg_size_pretty(pg_total_relation_size(child.oid)) AS size
FROM pg_inherits JOIN pg_class parent ON pg_inherits.inhparent = parent.oid
JOIN pg_class child ON pg_inherits.inhrelid = child.oid
WHERE parent.relname = 'zdata_trail_fitting'
ORDER BY child.relname DESC LIMIT 12;"

# 汇总：每个用例的顶层耗时（Execution Time / 首次 Planning Time）
{
  echo ""
  echo "---- 各用例耗时（取自 EXPLAIN ANALYZE 输出）----"
  for f in "${OUT_DIR}"/[0-9]*.txt; do
    name="$(basename "$f" .txt)"
    plan="$(grep -m1 'Planning Time' "$f" || true)"
    exec_line="$(grep -m1 'Execution Time' "$f" || true)"
    if [[ -n "$exec_line" ]]; then
      echo "${name}: ${exec_line#*: }"
    elif [[ -n "$plan" ]]; then
      echo "${name}: ${plan#*: }"
    else
      echo "${name}: (非 EXPLAIN 用例)"
    fi
  done
} | tee -a "${OUT_DIR}/summary.txt"

echo "完成，结果目录: ${OUT_DIR}" | tee -a "${OUT_DIR}/summary.txt"

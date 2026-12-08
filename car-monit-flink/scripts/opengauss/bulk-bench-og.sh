#!/usr/bin/env bash
# ============================================================================
# openGauss 7.0 造数吞吐基准套件
#
# 与 PostgreSQL 版 scripts/bulk-bench.sh 的关系：
#   同一个思路（同一台机器、同一份负载、交替多轮），但 openGauss 有三处硬差异，
#   不能直接复用原脚本：
#     1) 没有 citus columnar，列存是建表选项 WITH (ORIENTATION=COLUMN, COMPRESSION=...)
#        —— 压缩算法不能在会话里 SET，必须重建表，所以每个 case 都重建；
#     2) 没有 pg_partitioned_table，也没有 PARTITION OF，冷热分层那套不适用；
#     3) 列存不支持唯一索引 / ON CONFLICT（psort 限制），基准表一律不带索引。
#
# 安全约定：只操作独立 schema（默认 og_bench），表结构从 jl_data01 LIKE 复制，
#          绝不 TRUNCATE 正式表。
#
# 用法：
#   ./scripts/opengauss/bulk-bench-og.sh                          # 默认矩阵
#   ./scripts/opengauss/bulk-bench-og.sh --rows 3000000 --threads 3
#   ./scripts/opengauss/bulk-bench-og.sh --cases gen-only,col-high-500k
#   ./scripts/opengauss/bulk-bench-og.sh --jar /path/to/other.jar --label baseline
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
JAR="${JAR:-$ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
OG_HOST="${OG_HOST:-127.0.0.1}"
OG_PORT="${OG_PORT:-5432}"
OG_USER="${OG_USER:-gaussdb}"
OG_PASSWORD="${OG_PASSWORD:-Gauss@2026og}"
OG_DB="${OG_DB:-ruoyi}"
SRC_SCHEMA="${SRC_SCHEMA:-jl_data01}"
BENCH_SCHEMA="${BENCH_SCHEMA:-og_bench}"
JAVA_BIN="${JAVA_BIN:-java}"
OUT_DIR="${OUT_DIR:-$ROOT/runtime-logs/bench-og}"
LABEL="${LABEL:-run}"

TABLES=(
  ods_rt_szdn_snapshot_flow_addcode
  ods_rt_szdn_snapshot_flow_provcapture_addcode
  ods_rt_szdn_snapshot_flow_stationcapture_addcode
  ods_lwzxsfsj_fee_records_01
  ods_lwzxsfsj_fee_station_enter_01
  ods_lwzxsfsj_fee_station_exit_01
  ods_szdn_province_border_vehicle_weight_newstructure
  ods_cxzt_fwqclls
)

GANTRY_ROWS=3000000
SIDE_ROWS=200000
THREADS=3
CASES="gen-only,col-high-single,col-high-500k,col-high-100k,col-low-500k"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rows)    GANTRY_ROWS="$2"; shift 2 ;;
    --side)    SIDE_ROWS="$2"; shift 2 ;;
    --threads) THREADS="$2"; shift 2 ;;
    --cases)   CASES="$2"; shift 2 ;;
    --jar)     JAR="$2"; shift 2 ;;
    --label)   LABEL="$2"; shift 2 ;;
    --out)     OUT_DIR="$2"; shift 2 ;;
    *) echo "未知参数: $1"; exit 2 ;;
  esac
done

mkdir -p "$OUT_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
CSV="$OUT_DIR/bulk-bench-og-$LABEL-$STAMP.csv"
echo "label,case,compression,commit_rows,threads,target_rows,seconds,rows_per_sec,gantry_bytes,bytes_per_row" > "$CSV"

psql_q() { PGPASSWORD="$OG_PASSWORD" psql -h "$OG_HOST" -p "$OG_PORT" -U "$OG_USER" -d "$OG_DB" -tAc "$1" 2>/dev/null; }

prepare_tables() {
  local compression="$1" t
  psql_q "DROP SCHEMA IF EXISTS $BENCH_SCHEMA CASCADE;" >/dev/null
  psql_q "CREATE SCHEMA $BENCH_SCHEMA;" >/dev/null
  for t in "${TABLES[@]}"; do
    psql_q "CREATE TABLE $BENCH_SCHEMA.$t (LIKE $SRC_SCHEMA.$t INCLUDING DEFAULTS) \
WITH (ORIENTATION=COLUMN, COMPRESSION=$compression);" >/dev/null
  done
  # 建表失败必须立刻报错：psql_q 吞掉了 stderr，否则会跑成「表不存在」的假失败
  local n
  n=$(psql_q "SELECT count(*) FROM pg_tables WHERE schemaname='$BENCH_SCHEMA';")
  if [[ "${n:-0}" -lt ${#TABLES[@]} ]]; then
    echo "  [prepare] 基准表创建失败（$n/${#TABLES[@]}），COMPRESSION=$compression" >&2
    return 1
  fi
}

gantry_bytes() {
  psql_q "SELECT COALESCE(pg_total_relation_size('$BENCH_SCHEMA.ods_rt_szdn_snapshot_flow_addcode'::regclass),0);"
}

run_case() {
  local name="$1" compression="$2" commit_rows="$3" dry="$4"
  prepare_tables "$compression"

  local args=(
    "$JAVA_BIN" -Xms1g -Xmx2g -Dfile.encoding=UTF-8 -jar "$JAR"
    --mode=bulk
    --jdbc-url="jdbc:postgresql://$OG_HOST:$OG_PORT/$OG_DB?currentSchema=$SRC_SCHEMA"
    --jdbc-user="$OG_USER" --jdbc-password="$OG_PASSWORD"
    --schema="$BENCH_SCHEMA"
    --rows="$SIDE_ROWS"
    --table-rows="gantry=$GANTRY_ROWS,fee=$SIDE_ROWS,trail=$SIDE_ROWS,enter=$SIDE_ROWS,exit=$SIDE_ROWS,prov=$SIDE_ROWS,station=$SIDE_ROWS,weight=$SIDE_ROWS,service=$SIDE_ROWS"
    --threads="$THREADS" --days=90 --seed-trails=false
    --skip-analyze=true
  )
  [[ "$commit_rows" != "0" ]] && args+=("--commit-rows=$commit_rows")
  [[ "$dry" == "1" ]] && args+=("--dry-run=true")

  local t0 t1 secs rows_per_sec bytes bpr rc
  t0=$(date +%s%N)
  "${args[@]}" > "$OUT_DIR/$LABEL-$STAMP-$name.log" 2>&1
  rc=$?
  t1=$(date +%s%N)
  secs=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.2f",(b-a)/1e9}')

  if [[ $rc -ne 0 ]]; then
    echo "  [$name] 失败（rc=$rc），见 $OUT_DIR/$LABEL-$STAMP-$name.log" >&2
    echo "$LABEL,$name,$compression,$commit_rows,$THREADS,$GANTRY_ROWS,FAILED,,," >> "$CSV"
    return
  fi

  rows_per_sec=$(awk -v r="$GANTRY_ROWS" -v s="$secs" 'BEGIN{printf "%.0f", r/s}')
  bytes=$(gantry_bytes)
  bpr=$(awk -v b="${bytes:-0}" -v r="$GANTRY_ROWS" 'BEGIN{printf "%.1f", (r>0? b/r : 0)}')
  printf '  %-18s %8ss  %9s 行/s  %7s B/行\n' "$name" "$secs" "$rows_per_sec" "$bpr"
  echo "$LABEL,$name,$compression,$commit_rows,$THREADS,$GANTRY_ROWS,$secs,$rows_per_sec,$bytes,$bpr" >> "$CSV"
}

echo "== 环境 =="
echo "openGauss : $(psql_q 'select version()' | cut -c1-60)"
echo "cgroup CPU: $(nproc) 核可见"
echo "磁盘可用  : $(df -h / | awk 'NR==2{print $4}')"
echo "jar       : $JAR"
echo "label     : $LABEL"
echo "目标行数  : gantry=$GANTRY_ROWS, 其他表各 $SIDE_ROWS, threads=$THREADS"
echo "基准 schema: $BENCH_SCHEMA（结构复制自 $SRC_SCHEMA）"
echo

IFS=',' read -ra CASE_LIST <<< "$CASES"
for c in "${CASE_LIST[@]}"; do
  case "$c" in
    gen-only)        run_case "gen-only"        "HIGH"  "0"     "1" ;;
    col-high-single) run_case "col-high-single" "HIGH"  "0"     "0" ;;
    col-high-500k)   run_case "col-high-500k"   "HIGH"  "500000" "0" ;;
    col-high-100k)   run_case "col-high-100k"   "HIGH"  "100000" "0" ;;
    # openGauss 7.0 列存只支持 COMPRESSION=LOW / HIGH（MEDIUM、NONE 建表直接报
    # Invalid string for "COMPRESSION" option，实测见 docs/flink/20 §2）
    col-low-500k)    run_case "col-low-500k"    "LOW"   "500000" "0" ;;
    col-high-1m)     run_case "col-high-1m"     "HIGH"  "1000000" "0" ;;
    *) echo "跳过未知 case: $c" ;;
  esac
done

echo
echo "== 结果 =="
cat "$CSV"
echo
echo "CSV: $CSV"

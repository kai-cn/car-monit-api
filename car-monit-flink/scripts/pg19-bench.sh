#!/usr/bin/env bash
# ============================================================================
# PG19 造数基准套件（本文件只服务 PostgreSQL 19 实验环境，不影响 PG15/OG7 脚本）
#
# 目的：在同一台机器、同一个 PG19 实例、同一份负载下，量化
#      「COPY 协议（text/binary）」「并行度」「分批提交」「索引/UNLOGGED」
#      对造数吞吐的影响，输出 CSV + Markdown 表格。
#
# 用法：
#   ./scripts/pg19-bench.sh --case gantry_3m --threads 4 --reps 3
#   ./scripts/pg19-bench.sh --case gantry_3m --threads 4,8,16,32 --reps 3
#   ./scripts/pg19-bench.sh --case gantry_3m --dry-run
#
# 环境变量：
#   PG19_JDBC_URL   默认 jdbc:postgresql://127.0.0.1:5433/routechk2?currentSchema=jl_data01
#   PG19_USER/PG19_PASSWORD  默认 gaussdb/gaussdb
#   JAR             默认 flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar
#   JAVA_BIN        默认 /opt/jdk/jdk-11.0.22+7/bin/java
#
# 安全约定：
#   本脚本只 TRUNCATE jl_data01 下的 9 张流水/轨迹表（PG19 是独立容器与独立卷，
#   与 PG15 的 routechk2 不共享存储）。不触碰任何其他 schema。
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAR="${JAR:-$ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
JAVA_BIN="${JAVA_BIN:-/opt/jdk/jdk-11.0.22+7/bin/java}"
PG19_JDBC_URL="${PG19_JDBC_URL:-jdbc:postgresql://127.0.0.1:5433/routechk2?currentSchema=jl_data01}"
PG19_USER="${PG19_USER:-gaussdb}"
PG19_PASSWORD="${PG19_PASSWORD:-gaussdb}"
PG19_CONTAINER="${PG19_CONTAINER:-car-monit-pg19}"
OUT_DIR="${OUT_DIR:-$ROOT/runtime-logs/pg19-bench}"

CASE="gantry_3m"
THREADS_LIST="4"
REPS=3
COMMIT_ROWS=1000000
DAYS=90
DRY=0
COPY_FORMAT="text"
FREEZE=0
FREEZE_PIPE=0
END_FIXED="2026-12-08T12:00:00+08:00"
EXTRA_ARGS=""

# 负载定义：与 19 号文档 §2 的 300 万基准对齐（门架 300 万 + 8 表各 20 万）
case_load() {
  case "$1" in
    gantry_3m)  ROWS=200000; TABLE_ROWS="gantry=3000000,fee=200000,enter=200000,exit=200000,prov=200000,station=200000,weight=200000,service=200000";;
    gantry_10m) ROWS=500000; TABLE_ROWS="gantry=10000000,fee=500000,enter=500000,exit=500000,prov=500000,station=500000,weight=500000,service=500000";;
    dataset_660k) ROWS=20000; TABLE_ROWS="gantry=500000,fee=20000,enter=20000,exit=20000,prov=20000,station=20000,weight=20000,service=20000";;
    *) echo "未知 case: $1（可选 gantry_3m / gantry_10m / dataset_660k）" >&2; exit 2;;
  esac
}

while [ $# -gt 0 ]; do
  case "$1" in
    --case) CASE="$2"; shift 2;;
    --threads) THREADS_LIST="$2"; shift 2;;
    --reps) REPS="$2"; shift 2;;
    --commit-rows) COMMIT_ROWS="$2"; shift 2;;
    --days) DAYS="$2"; shift 2;;
    --dry-run) DRY=1; shift;;
    --copy-format) COPY_FORMAT="$2"; shift 2;;
    --freeze) FREEZE=1; shift;;
    --freeze-pipeline) FREEZE_PIPE=1; shift;;
    --end) END_FIXED="$2"; shift 2;;
    --jar) JAR="$2"; shift 2;;
    --extra) EXTRA_ARGS="$2"; shift 2;;
    --out) OUT_DIR="$2"; shift 2;;
    *) echo "未知参数: $1" >&2; exit 2;;
  esac
done

case_load "$CASE"
mkdir -p "$OUT_DIR"
CSV="$OUT_DIR/runs.csv"
if [ ! -f "$CSV" ]; then
  echo "ts,case,mode,threads,rep,rows,total_seconds,rows_per_sec,wall_seconds,commit_rows,jar" > "$CSV"
fi

psql_pg19() {
  docker exec -i "$PG19_CONTAINER" psql -U "$PG19_USER" -d routechk2 -q "$@"
}

truncate_all() {
  psql_pg19 <<'SQL'
TRUNCATE jl_data01.ods_rt_szdn_snapshot_flow_addcode,
         jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode,
         jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode,
         jl_data01.ods_lwzxsfsj_fee_records_01,
         jl_data01.ods_lwzxsfsj_fee_station_enter_01,
         jl_data01.ods_lwzxsfsj_fee_station_exit_01,
         jl_data01.ods_szdn_province_border_vehicle_weight_newstructure,
         jl_data01.ods_cxzt_fwqclls,
         jl_data01.zdata_trail_fitting;
SQL
}

run_once() {
  local threads="$1" rep="$2" mode="$3"
  [ "$FREEZE" = "1" ] && mode="${mode}-freeze"
  local log="$OUT_DIR/${CASE}-${mode}-t${threads}-r${rep}.log"
  local dry_flag=""
  [ "$mode" = "dry" ] && dry_flag="--dry-run=true"
  local freeze_args=""
  if [ "$FREEZE" = "1" ]; then
    # FREEZE 要求整表单事务：commit-rows 必须为 0
    freeze_args="--freeze=true"
    COMMIT_ROWS=0
    [ "$FREEZE_PIPE" = "1" ] && freeze_args="--freeze=true --freeze-pipeline=true"
  fi
  local start end wall
  start=$(date +%s.%N)
  "$JAVA_BIN" -Xms1g -Xmx4g -jar "$JAR" --mode=bulk \
    --jdbc-url="$PG19_JDBC_URL" --jdbc-user="$PG19_USER" --jdbc-password="$PG19_PASSWORD" \
    --rows="$ROWS" --table-rows="$TABLE_ROWS" --threads="$threads" --days="$DAYS" \
    --end="$END_FIXED" --seed=20261202 --seed-trails=false --commit-rows="$COMMIT_ROWS" \
    --copy-format="$COPY_FORMAT" $freeze_args \
    --skip-analyze=true $dry_flag $EXTRA_ARGS > "$log" 2>&1
  end=$(date +%s.%N)
  wall=$(echo "$end - $start" | bc)
  local total_seconds rows rps
  total_seconds=$(grep -o '批量生成完成: 并行度=[0-9]*, 总行数=[0-9]*, 耗时=[0-9.]*s' "$log" | sed -E 's/.*耗时=([0-9.]+)s/\1/' | tail -1)
  rows=$(grep -o '总行数=[0-9]*' "$log" | tail -1 | cut -d= -f2)
  rps=$(grep -o '吞吐=[0-9]* 行/s' "$log" | tail -1 | grep -o '[0-9]*')
  if [ -z "$total_seconds" ]; then
    echo "!! 运行失败，见 $log" >&2
    tail -5 "$log" >&2
    return 1
  fi
  echo "$(date -Iseconds),$CASE,$mode,$threads,$rep,$rows,$total_seconds,$rps,$wall,$COMMIT_ROWS,$(basename "$JAR")" >> "$CSV"
  printf '  %s t=%s r%s: %s 行/s（rows=%s, total=%ss, wall=%ss）\n' "$mode" "$threads" "$rep" "$rps" "$rows" "$total_seconds" "$wall"
}

echo "PG19 基准开始：case=$CASE threads=$THREADS_LIST reps=$REPS commit=$COMMIT_ROWS dry=$DRY format=$COPY_FORMAT"
echo "  jar=$JAR"
echo "  out=$OUT_DIR"

for t in ${THREADS_LIST//,/ }; do
  for ((r=1; r<=REPS; r++)); do
    if [ "$DRY" = "1" ]; then
      run_once "$t" "$r" "dry"
    else
      truncate_all
      run_once "$t" "$r" "$COPY_FORMAT"
    fi
  done
done

echo "完成，明细：$CSV"

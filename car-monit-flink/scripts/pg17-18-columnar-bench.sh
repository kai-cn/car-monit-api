#!/usr/bin/env bash
# ============================================================================
# PG16/17/18 + Citus columnar 同条件造数基准
#
# 目的：回答「同一份负载、同一台机器、同一 Citus 版本，PG17/18 的列存写入
#       是否比上一版 PG16 列存基线更快/更省」。
#
# 与 pg19-bench.sh / pg19-colab.sh 的区别：
#   * 不绑定 PG19 容器，端口、psql、JDBC URL 全部参数化；
#   * 显式传 --copy-format=binary（上一版 PG16 371k 基线就是 binary/2 线程/1M 提交）；
#   * 支持 --storage=columnar|heap|both，both 时按轮交替，抵消磁盘漂移；
#   * 输出 CSV（每轮一行）+ 汇总表，便于跨版本拼接。
#
# 用法：
#   ./scripts/pg17-18-columnar-bench.sh --port 55416 --label pg16 \
#     --storage both --reps 5 --threads 2 --commit-rows 1000000
#
#   ./scripts/pg17-18-columnar-bench.sh --port 55418 --label pg18 \
#     --storage columnar --reps 5 --threads 2 --commit-rows 1000000
#
# 约定：
#   * 目标库必须已有 jl_data01 的 01/02 建表结果（不含 03 索引）；
#   * 基准 schema 由本脚本创建/删除，不触碰 jl_data01；
#   * 目标实例的 shared_buffers 等参数由调用方固定；脚本只记录，不修改实例参数。
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAR="${JAR:-$ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
JAVA_BIN="${JAVA_BIN:-/usr/lib/jvm/java-17-openjdk-amd64/bin/java}"
PSQL_BIN="${PSQL_BIN:-psql}"

PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-55418}"
PGUSER="${PGUSER:-gaussdb}"
PGPASSWORD="${PGPASSWORD:-gaussdb}"
PGDB="${PGDB:-routechk2}"
export PGPASSWORD

LABEL="${LABEL:-pg18}"
CASE_NAME="gantry_3m"
STORAGE="columnar"
COMPRESSION="zstd"
REPS=5
WARMUP=1
THREADS=2
COMMIT_ROWS=1000000
DAYS=90
COPY_FORMAT="binary"
END_FIXED="2026-12-08T12:00:00+08:00"
SEED=20261202
DROP_CACHES=1
HEAP_MODE="logged"     # logged | unlogged：heap 对照组是否用 UNLOGGED（口径必须记录）
CHECKPOINT_BETWEEN=1   # 每轮计时前 CHECKPOINT，避免 checkpoint 落进计时窗口
# 列存 stripe/chunk 行数上限。注意：这两个值在建表期固化到 columnar.options，
# 造数阶段的 SET 对已存在的表无效（EV-11），因此这里在建表后用 ALTER TABLE 落库。
STRIPE_ROWS=""         # 空=库默认 150000
CHUNK_ROWS=""          # 空=库默认 10000
OUT_DIR="${OUT_DIR:-$ROOT/runtime-logs/pg17-18-columnar}"
EXTRA_ARGS=""
JAVA_OPTS="${JAVA_OPTS:--Xms1g -Xmx2g}"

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
    --port) PGPORT="$2"; shift 2;;
    --host) PGHOST="$2"; shift 2;;
    --db) PGDB="$2"; shift 2;;
    --user) PGUSER="$2"; shift 2;;
    --password) PGPASSWORD="$2"; shift 2; export PGPASSWORD;;
    --label) LABEL="$2"; shift 2;;
    --case) CASE_NAME="$2"; shift 2;;
    --storage) STORAGE="$2"; shift 2;;
    --compression) COMPRESSION="$2"; shift 2;;
    --reps) REPS="$2"; shift 2;;
    --warmup) WARMUP="$2"; shift 2;;
    --threads) THREADS="$2"; shift 2;;
    --commit-rows) COMMIT_ROWS="$2"; shift 2;;
    --days) DAYS="$2"; shift 2;;
    --copy-format) COPY_FORMAT="$2"; shift 2;;
    --no-drop-caches) DROP_CACHES=0; shift;;
    --heap-logged) HEAP_MODE="logged"; shift;;
    --heap-unlogged) HEAP_MODE="unlogged"; shift;;
    --no-checkpoint-between) CHECKPOINT_BETWEEN=0; shift;;
    --stripe-rows) STRIPE_ROWS="$2"; shift 2;;
    --chunk-rows) CHUNK_ROWS="$2"; shift 2;;
    --jar) JAR="$2"; shift 2;;
    --java) JAVA_BIN="$2"; shift 2;;
    --psql) PSQL_BIN="$2"; shift 2;;
    --extra) EXTRA_ARGS="$2"; shift 2;;
    --out) OUT_DIR="$2"; shift 2;;
    *) echo "未知参数: $1" >&2; exit 2;;
  esac
done

case "$STORAGE" in columnar|heap|both) ;; *) echo "--storage 只能是 columnar/heap/both" >&2; exit 2;; esac
[ -f "$JAR" ] || { echo "jar 不存在: $JAR" >&2; exit 2; }
command -v "$PSQL_BIN" >/dev/null || { echo "psql 不存在: $PSQL_BIN" >&2; exit 2; }
[ -x "$JAVA_BIN" ] || { echo "java 不存在: $JAVA_BIN" >&2; exit 2; }

case_load "$CASE_NAME"
mkdir -p "$OUT_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
CSV="$OUT_DIR/${LABEL}-${CASE_NAME}-${STAMP}.csv"
echo "ts,label,case,storage,compression,copy_format,threads,commit_rows,rep,order,rows,total_seconds,rows_per_sec,wall_seconds,gantry_bytes,bytes_per_row,port,db,heap_mode" > "$CSV"

psql_q() {
  "$PSQL_BIN" -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDB" -v ON_ERROR_STOP=1 -tAc "$1" 2>&1
}
psql_c() {
  "$PSQL_BIN" -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDB" -v ON_ERROR_STOP=1 -q -c "$1" 2>&1
}

schema_for() {
  local storage="$1"
  echo "bench_${storage}_${LABEL//[^a-zA-Z0-9_]/_}"
}

prepare_schema() {
  local storage="$1" schema
  schema="$(schema_for "$storage")"
  psql_c "DROP SCHEMA IF EXISTS $schema CASCADE; CREATE SCHEMA $schema;" || return 1
  local t
  for t in "${TABLES[@]}"; do
    if [ "$storage" = "columnar" ]; then
      psql_c "SET columnar.compression='$COMPRESSION'; CREATE TABLE $schema.$t (LIKE jl_data01.$t INCLUDING DEFAULTS) USING columnar;" || return 1
      apply_columnar_options "$schema.$t" || return 1
    else
      if [ "$HEAP_MODE" = "unlogged" ]; then
        psql_c "CREATE UNLOGGED TABLE $schema.$t (LIKE jl_data01.$t INCLUDING DEFAULTS);" || return 1
      else
        psql_c "CREATE TABLE $schema.$t (LIKE jl_data01.$t INCLUDING DEFAULTS);" || return 1
      fi
    fi
  done
  local n
  n="$(psql_q "SELECT count(*) FROM pg_tables WHERE schemaname='$schema';")"
  [ "${n:-0}" -eq "${#TABLES[@]}" ] || { echo "[prepare] $schema 建表失败: $n/${#TABLES[@]}" >&2; return 1; }
}

# 列存 stripe/chunk 是建表期固化的 reloption：ALTER TABLE ... SET (...) 才会对后续 COPY 生效。
apply_columnar_options() {
  local rel="$1" opts=""
  [ -n "$STRIPE_ROWS" ] && opts+="columnar.stripe_row_limit=$STRIPE_ROWS,"
  [ -n "$CHUNK_ROWS" ] && opts+="columnar.chunk_group_row_limit=$CHUNK_ROWS,"
  [ -z "$opts" ] && return 0
  psql_c "ALTER TABLE $rel SET (${opts%,});" || return 1
}

truncate_schema() {
  local schema="$1" sql="TRUNCATE " t
  for t in "${TABLES[@]}"; do sql+="$schema.$t,"; done
  sql="${sql%,}"
  psql_c "$sql" >/dev/null || return 1
}

drop_caches() {
  [ "$DROP_CACHES" = "1" ] || return 0
  sync
  (echo 3 > /proc/sys/vm/drop_caches) 2>/dev/null || true
}

run_once() {
  local storage="$1" rep="$2" order="$3" schema log start end wall total rows rps bytes bpr rc
  schema="$(schema_for "$storage")"
  log="$OUT_DIR/${LABEL}-${storage}-${COMPRESSION}-t${THREADS}-c${COMMIT_ROWS}-r${rep}.log"
  truncate_schema "$schema" || return 1
  drop_caches
  # 计时窗口前强制 checkpoint：清掉上一轮的脏页与 WAL 预算，避免 checkpoint
  # 撞进本轮计时（否则同一条命令会因 checkpoint 落在窗口内而出现 2 倍抖动）。
  [ "$CHECKPOINT_BETWEEN" = "1" ] && psql_c "CHECKPOINT;" >/dev/null
  start=$(date +%s.%N)
  "$JAVA_BIN" $JAVA_OPTS -Dfile.encoding=UTF-8 -jar "$JAR" --mode=bulk \
    --jdbc-url="jdbc:postgresql://$PGHOST:$PGPORT/$PGDB" \
    --jdbc-user="$PGUSER" --jdbc-password="$PGPASSWORD" \
    --schema="$schema" \
    --rows="$ROWS" --table-rows="$TABLE_ROWS" --threads="$THREADS" --days="$DAYS" \
    --end="$END_FIXED" --seed="$SEED" --seed-trails=false \
    --commit-rows="$COMMIT_ROWS" --copy-format="$COPY_FORMAT" \
    --skip-analyze=true $EXTRA_ARGS > "$log" 2>&1
  rc=$?
  end=$(date +%s.%N)
  wall=$(awk -v a="$start" -v b="$end" 'BEGIN{printf "%.2f", b-a}')
  if [ "$rc" -ne 0 ]; then
    echo "!! $LABEL/$storage r$rep 失败（rc=$rc），见 $log" >&2
    tail -5 "$log" >&2
    return 1
  fi
  total=$(grep -o '数据写入完成: 总行数=[0-9]*, 写入耗时=[0-9.]*s' "$log" | tail -1 | sed -E 's/.*总行数=([0-9]+).*/\1/')
  rows=$(grep -o '数据写入完成: 总行数=[0-9]*' "$log" | tail -1 | cut -d= -f2)
  rps=$(grep -o '写入吞吐=[0-9]* 行/s' "$log" | tail -1 | grep -o '[0-9]*')
  if [ -z "${total:-}" ] || [ -z "${rows:-}" ] || [ -z "${rps:-}" ]; then
    echo "!! $LABEL/$storage r$rep 无法解析吞吐，见 $log" >&2
    return 1
  fi
  bytes=$(psql_q "SELECT pg_total_relation_size('$schema.ods_rt_szdn_snapshot_flow_addcode');" | tr -d ' ')
  bpr=$(awk -v b="${bytes:-0}" -v r="$rows" 'BEGIN{printf "%.1f", (r>0? b/r:0)}')
  if [ "$rep" -gt 0 ]; then
    echo "$(date -Iseconds),$LABEL,$CASE_NAME,$storage,$COMPRESSION,$COPY_FORMAT,$THREADS,$COMMIT_ROWS,$rep,$order,$rows,$total,$rps,$wall,${bytes:-0},$bpr,$PGPORT,$PGDB,$HEAP_MODE" >> "$CSV"
  fi
  printf '  %-8s r%-2s %-2s %9s 行/s  %6s B/行  wall=%ss\n' "$storage" "$rep" "$order" "$rps" "$bpr" "$wall"
}

if [ "$STORAGE" != "heap" ]; then
  am="$(psql_q "SELECT count(*) FROM pg_am WHERE amname='columnar';")"
  [ "${am:-0}" = "1" ] || { echo "目标实例没有 columnar 访问方法：请先 CREATE EXTENSION citus_columnar;" >&2; exit 2; }
fi

echo "== PG16/17/18 列存基准 =="
echo "  label      : $LABEL"
echo "  target     : $PGHOST:$PGPORT/$PGDB (user=$PGUSER)"
echo "  version    : $(psql_q 'select version()' | cut -c1-70)"
echo "  storage    : $STORAGE  compression=$COMPRESSION  copy=$COPY_FORMAT  heap=$HEAP_MODE  checkpoint_between=$CHECKPOINT_BETWEEN  stripe=${STRIPE_ROWS:-default}  chunk=${CHUNK_ROWS:-default}"
echo "  load       : $CASE_NAME rows=$ROWS table_rows=$TABLE_ROWS threads=$THREADS commit=$COMMIT_ROWS"
echo "  jar        : $JAR"
echo "  out        : $CSV"
echo

if [ "$STORAGE" = "both" ]; then
  prepare_schema heap || exit 1
  prepare_schema columnar || exit 1
else
  prepare_schema "$STORAGE" || exit 1
fi

if [ "${WARMUP:-0}" -gt 0 ]; then
  echo "-- warmup（不计入统计） --"
  if [ "$STORAGE" = "both" ]; then
    run_once heap 0 W || exit 1
    run_once columnar 0 W || exit 1
  else
    run_once "$STORAGE" 0 W || exit 1
  fi
fi

for r in $(seq 1 "$REPS"); do
  if [ "$STORAGE" = "both" ]; then
    if [ $((r % 2)) -eq 1 ]; then
      run_once heap "$r" AB || exit 1
      run_once columnar "$r" AB || exit 1
    else
      run_once columnar "$r" BA || exit 1
      run_once heap "$r" BA || exit 1
    fi
  else
    run_once "$STORAGE" "$r" "--" || exit 1
  fi
done

echo
python3 - "$CSV" <<'PY'
import csv, statistics, sys
path = sys.argv[1]
rows = list(csv.DictReader(open(path)))
print(f"CSV: {path}")
print(f"{'storage':<12}{'n':>4}{'median':>12}{'min':>10}{'max':>10}{'B/row':>9}")
for storage in sorted({r['storage'] for r in rows}):
    vals = [int(r['rows_per_sec']) for r in rows if r['storage'] == storage]
    bpr = [float(r['bytes_per_row']) for r in rows if r['storage'] == storage]
    print(f"{storage:<12}{len(vals):>4}{statistics.median(vals):>12.0f}{min(vals):>10}{max(vals):>10}{statistics.median(bpr):>9.1f}")
if {'heap','columnar'} <= {r['storage'] for r in rows}:
    h = [int(r['rows_per_sec']) for r in rows if r['storage'] == 'heap']
    c = [int(r['rows_per_sec']) for r in rows if r['storage'] == 'columnar']
    print(f"columnar / heap = {statistics.median(c)/statistics.median(h):.3f}x")
PY

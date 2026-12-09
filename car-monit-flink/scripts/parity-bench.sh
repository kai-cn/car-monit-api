#!/usr/bin/env bash
# ============================================================================
# 同机同负载口径复核（PG16 + Citus columnar  vs  openGauss 7.0 列存）
#
# 为什么需要这个脚本：
#   `docs/flink/19` 的 PG 侧数字与 `docs/flink/20` 的 openGauss 侧数字来自
#   不同轮次、不同行数（80 万 / 300 万 / 2.7 亿）、不同存储（heap / columnar），
#   直接相除得到「2.26×」属于错误归因。本脚本把两边拉到同一口径：
#     同一台机器、同一个 jar、同一份 --table-rows、同一线程数、同一 CPU 亲和、
#     每种存储各自重建表（体积也各自重新量）。
#
# 口径约定：
#   * 吞吐 = jar 自报的「总行数 / 写入耗时」，与全量装载日志同一口径；
#   * 同时记录 wall（含 JVM 启动），便于看端到端差异；
#   * B/行 只算门架表 pg_total_relation_size / 门架行数。
#
# 用法：
#   ./scripts/parity-bench.sh --engine pg --storage columnar --compression zstd --reps 3
#   ./scripts/parity-bench.sh --engine og --storage columnar --compression HIGH --reps 3
#   ./scripts/parity-bench.sh --engine pg --storage heap --reps 3
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAR="${JAR:-$ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
ENGINE="pg"
STORAGE="columnar"
COMPRESSION=""
GANTRY_ROWS=3000000
SIDE_ROWS=200000
THREADS=3
REPS=3
COMMIT_ROWS=500000
CPUS="${CPUS:-0-3}"
LABEL="parity"
OUT_DIR="${OUT_DIR:-$ROOT/runtime-logs/parity}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --engine)      ENGINE="$2"; shift 2 ;;
    --storage)     STORAGE="$2"; shift 2 ;;
    --compression) COMPRESSION="$2"; shift 2 ;;
    --rows)        GANTRY_ROWS="$2"; shift 2 ;;
    --side)        SIDE_ROWS="$2"; shift 2 ;;
    --threads)     THREADS="$2"; shift 2 ;;
    --reps)        REPS="$2"; shift 2 ;;
    --commit-rows) COMMIT_ROWS="$2"; shift 2 ;;
    --cpus)        CPUS="$2"; shift 2 ;;
    --label)       LABEL="$2"; shift 2 ;;
    --out)         OUT_DIR="$2"; shift 2 ;;
    *) echo "未知参数: $1"; exit 2 ;;
  esac
done

if [[ "$ENGINE" == "pg" ]]; then
  PGPORT_B="${PGPORT_B:-5433}"; PGUSER_B="${PGUSER_B:-gaussdb}"; PGPASS_B="${PGPASS_B:-gaussdb}"
  BENCH_SCHEMA="${BENCH_SCHEMA:-parity_pg}"
else
  PGPORT_B="${OG_PORT:-5432}"; PGUSER_B="${OG_USER:-gaussdb}"; PGPASS_B="${OG_PASSWORD:-Gauss@2026og}"
  BENCH_SCHEMA="${BENCH_SCHEMA:-parity_og}"
fi
PGHOST_B="${PGHOST_B:-127.0.0.1}"
PGDB_B="${PGDB_B:-ruoyi}"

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

mkdir -p "$OUT_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
CSV="$OUT_DIR/parity-$LABEL-$STAMP.csv"
echo "label,engine,storage,compression,rep,total_rows,write_seconds,rows_per_sec_wall,wall_seconds,gantry_bytes,bytes_per_row" > "$CSV"

q() { PGPASSWORD="$PGPASS_B" psql -h "$PGHOST_B" -p "$PGPORT_B" -U "$PGUSER_B" -d "$PGDB_B" -tAc "$1" 2>/dev/null; }

prepare() {
  q "DROP SCHEMA IF EXISTS $BENCH_SCHEMA CASCADE;" >/dev/null
  q "CREATE SCHEMA $BENCH_SCHEMA;" >/dev/null
  local t
  for t in "${TABLES[@]}"; do
    if [[ "$ENGINE" == "pg" ]]; then
      if [[ "$STORAGE" == "columnar" ]]; then
        q "SET columnar.compression='${COMPRESSION:-zstd}'; CREATE TABLE $BENCH_SCHEMA.$t (LIKE jl_data01.$t INCLUDING DEFAULTS) USING columnar;" >/dev/null
      else
        q "CREATE TABLE $BENCH_SCHEMA.$t (LIKE jl_data01.$t INCLUDING DEFAULTS);" >/dev/null
      fi
    else
      if [[ "$STORAGE" == "columnar" ]]; then
        q "CREATE TABLE $BENCH_SCHEMA.$t (LIKE jl_data01.$t INCLUDING DEFAULTS) WITH (ORIENTATION=COLUMN, COMPRESSION=${COMPRESSION:-HIGH});" >/dev/null
      else
        q "CREATE TABLE $BENCH_SCHEMA.$t (LIKE jl_data01.$t INCLUDING DEFAULTS);" >/dev/null
      fi
    fi
  done
  local n; n=$(q "SELECT count(*) FROM pg_tables WHERE schemaname='$BENCH_SCHEMA';")
  if [[ "${n:-0}" -lt ${#TABLES[@]} ]]; then
    echo "[prepare] 建表失败（$n/${#TABLES[@]}）" >&2; return 1
  fi
}

echo "== 环境 =="
echo "engine    : $ENGINE ($(q 'select version()' | cut -c1-48))"
echo "storage   : $STORAGE ${COMPRESSION:+($COMPRESSION)}"
echo "CPU 亲和  : taskset $CPUS（$(nproc) 核可见）"
echo "jar       : $JAR"
echo "规模      : gantry=$GANTRY_ROWS, 其余各 $SIDE_ROWS, threads=$THREADS, commit-rows=$COMMIT_ROWS"
echo

for rep in $(seq 1 "$REPS"); do
  prepare || exit 1
  LOG="$OUT_DIR/$LABEL-$STAMP-$ENGINE-$STORAGE${COMPRESSION:+-$COMPRESSION}-r$rep.log"
  t0=$(date +%s%N)
  taskset -c "$CPUS" java -Xms1g -Xmx2g -Dfile.encoding=UTF-8 -jar "$JAR" \
    --mode=bulk \
    --jdbc-url="jdbc:postgresql://$PGHOST_B:$PGPORT_B/$PGDB_B?currentSchema=jl_data01" \
    --jdbc-user="$PGUSER_B" --jdbc-password="$PGPASS_B" \
    --schema="$BENCH_SCHEMA" \
    --rows="$SIDE_ROWS" \
    --table-rows="gantry=$GANTRY_ROWS,fee=$SIDE_ROWS,trail=$SIDE_ROWS,enter=$SIDE_ROWS,exit=$SIDE_ROWS,prov=$SIDE_ROWS,station=$SIDE_ROWS,weight=$SIDE_ROWS,service=$SIDE_ROWS" \
    --threads="$THREADS" --days=90 --seed-trails=false \
    --commit-rows="$COMMIT_ROWS" --skip-analyze=true > "$LOG" 2>&1
  rc=$?
  t1=$(date +%s%N)
  wall=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.2f",(b-a)/1e9}')
  if [[ $rc -ne 0 ]]; then
    echo "  r$rep 失败（rc=$rc），见 $LOG" >&2
    echo "$LABEL,$ENGINE,$STORAGE,$COMPRESSION,$rep,FAILED,,,,," >> "$CSV"
    continue
  fi
  line=$(grep "数据写入完成" "$LOG" | tail -1)
  total=$(sed -n 's/.*总行数=\([0-9]*\).*/\1/p' <<<"$line")
  wsec=$(sed -n 's/.*写入耗时=\([0-9.]*\)s.*/\1/p' <<<"$line")
  bytes=$(q "SELECT COALESCE(pg_total_relation_size('$BENCH_SCHEMA.ods_rt_szdn_snapshot_flow_addcode'::regclass),0);")
  rps=$(awk -v r="${total:-0}" -v s="${wsec:-1}" 'BEGIN{printf "%.0f", (s>0? r/s:0)}')
  bpr=$(awk -v b="${bytes:-0}" -v r="$GANTRY_ROWS" 'BEGIN{printf "%.1f", (r>0? b/r:0)}')
  printf '  r%s  %9s 行/s（写入 %ss / wall %ss）  %6s B/行\n' "$rep" "$rps" "$wsec" "$wall" "$bpr"
  echo "$LABEL,$ENGINE,$STORAGE,$COMPRESSION,$rep,${total:-0},${wsec:-0},$rps,$wall,${bytes:-0},$bpr" >> "$CSV"
done

echo
echo "CSV: $CSV"

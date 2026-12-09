#!/usr/bin/env bash
# ============================================================================
# 存储引擎交替 A/B（heap vs columnar）——同一实例、同一负载、交替轮次
#
# 为什么需要专用脚本：
#   1. 本轮沙箱磁盘在反复 TRUNCATE + 重写 2.6 GB 表的过程中会**单调退化**
#      （实测同组 5 轮从 134k 掉到 100k），顺序跑完 A 再跑 B 会把「时间漂移」
#      记成「引擎差异」。必须 A/B 交替，且每轮前清页缓存。
#   2. 造数器的目标 schema 由 `--schema` 决定（默认 jl_data01），
#      JDBC URL 的 currentSchema **不生效**。曾因此把 bench 数据写进正式分区表，
#      造成 2.8 倍的假差异（见 22 号文档 §3.2）。本脚本强制显式传 --schema。
#
# 用法：
#   PG19_PORT=5432 PG19_PSQL_BIN=/usr/lib/postgresql/16/bin/psql \
#   PG19_JDBC_URL='jdbc:postgresql://127.0.0.1:5432/ruoyi' \
#   ./scripts/pg19-colab.sh --a bench_col --b bench_col_c --reps 5 --format binary
#
# 环境变量：
#   JAVA_BIN        默认 /usr/lib/jvm/java-11-openjdk-amd64/bin/java
#   JAVA_OPTS       默认 -Xms1g -Xmx2g（与 21 号文档 §4.1 同口径）
#   JAR             默认 target/flink-trail-simulator-1.0.0.jar
#   OUT_DIR         默认 runtime-logs/pg19-colab
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAR="${JAR:-$ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
JAVA_BIN="${JAVA_BIN:-/usr/lib/jvm/java-11-openjdk-amd64/bin/java}"
JAVA_OPTS="${JAVA_OPTS:--Xms1g -Xmx2g}"

PG19_JDBC_URL="${PG19_JDBC_URL:-jdbc:postgresql://127.0.0.1:5433/routechk2}"
PG19_USER="${PG19_USER:-gaussdb}"
PG19_PASSWORD="${PG19_PASSWORD:-gaussdb}"
PG19_PORT="${PG19_PORT:-5433}"
PG19_HOST="${PG19_HOST:-127.0.0.1}"
PG19_PSQL_BIN="${PG19_PSQL_BIN:-/opt/pg19/bin/psql}"

OUT_DIR="${OUT_DIR:-$ROOT/runtime-logs/pg19-colab}"

GROUP_A=""
GROUP_B=""
REPS=5
FORMAT="binary"
CASE_NAME="gantry_3m"
THREADS=2
COMMIT_ROWS=1000000
DAYS=90
END_FIXED="2026-12-08T12:00:00+08:00"
SEED=20261202
DROP_CACHES=1

case_load() {
  case "$1" in
    gantry_3m)  ROWS=200000; TABLE_ROWS="gantry=3000000,fee=200000,enter=200000,exit=200000,prov=200000,station=200000,weight=200000,service=200000";;
    gantry_10m) ROWS=500000; TABLE_ROWS="gantry=10000000,fee=500000,enter=500000,exit=500000,prov=500000,station=500000,weight=500000,service=500000";;
    *) echo "未知 case: $1（可选 gantry_3m / gantry_10m）" >&2; exit 2;;
  esac
}

while [ $# -gt 0 ]; do
  case "$1" in
    --a) GROUP_A="$2"; shift 2;;
    --b) GROUP_B="$2"; shift 2;;
    --reps) REPS="$2"; shift 2;;
    --format) FORMAT="$2"; shift 2;;
    --case) CASE_NAME="$2"; shift 2;;
    --threads) THREADS="$2"; shift 2;;
    --commit-rows) COMMIT_ROWS="$2"; shift 2;;
    --no-drop-caches) DROP_CACHES=0; shift;;
    --out) OUT_DIR="$2"; shift 2;;
    *) echo "未知参数: $1" >&2; exit 2;;
  esac
done

[ -n "$GROUP_A" ] && [ -n "$GROUP_B" ] || { echo "必须指定 --a 与 --b 两个 schema" >&2; exit 2; }
[ -f "$JAR" ] || { echo "jar 不存在: $JAR" >&2; exit 2; }

case_load "$CASE_NAME"
mkdir -p "$OUT_DIR"
CSV="$OUT_DIR/runs.csv"
[ -f "$CSV" ] || echo "ts,case,format,group,schema,rep,order,rows,total_seconds,rows_per_sec,wall_seconds,commit_rows,threads" > "$CSV"

psql_db() {
  "$PG19_PSQL_BIN" -h "$PG19_HOST" -p "$PG19_PORT" -U "$PG19_USER" -d "$1" -q "${@:2}"
}

# 库名从 JDBC URL 中取（形如 jdbc:postgresql://host:port/dbname?...）
DB_NAME="$(echo "$PG19_JDBC_URL" | sed -E 's#.*/([^/?]+)(\?.*)?$#\1#')"

truncate_schema() {
  local s="$1"
  psql_db "$DB_NAME" -c "TRUNCATE
    $s.ods_rt_szdn_snapshot_flow_addcode,
    $s.ods_rt_szdn_snapshot_flow_provcapture_addcode,
    $s.ods_rt_szdn_snapshot_flow_stationcapture_addcode,
    $s.ods_lwzxsfsj_fee_records_01,
    $s.ods_lwzxsfsj_fee_station_enter_01,
    $s.ods_lwzxsfsj_fee_station_exit_01,
    $s.ods_szdn_province_border_vehicle_weight_newstructure,
    $s.ods_cxzt_fwqclls" >/dev/null
}

drop_caches() {
  [ "$DROP_CACHES" = "1" ] || return 0
  sync
  # 容器内可能无权限，失败不致命（记录在日志里即可）
  echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true
}

run_group() {
  local schema="$1" rep="$2" order="$3"
  local log="$OUT_DIR/${CASE_NAME}-${schema}-r${rep}.log"
  local start end wall total rows rps
  truncate_schema "$schema"
  drop_caches
  start=$(date +%s.%N)
  "$JAVA_BIN" $JAVA_OPTS -jar "$JAR" --mode=bulk \
    --jdbc-url="$PG19_JDBC_URL" --jdbc-user="$PG19_USER" --jdbc-password="$PG19_PASSWORD" \
    --schema="$schema" \
    --rows="$ROWS" --table-rows="$TABLE_ROWS" --threads="$THREADS" --days="$DAYS" \
    --end="$END_FIXED" --seed="$SEED" --seed-trails=false --commit-rows="$COMMIT_ROWS" \
    --copy-format="$FORMAT" --skip-analyze=true > "$log" 2>&1
  local rc=$?
  end=$(date +%s.%N)
  wall=$(echo "$end - $start" | bc)
  total=$(grep -o '批量生成完成: 并行度=[0-9]*, 总行数=[0-9]*, 耗时=[0-9.]*s' "$log" | sed -E 's/.*耗时=([0-9.]+)s/\1/' | tail -1)
  rows=$(grep -o '总行数=[0-9]*' "$log" | tail -1 | cut -d= -f2)
  rps=$(grep -o '吞吐=[0-9]* 行/s' "$log" | tail -1 | grep -o '[0-9]*')
  if [ $rc -ne 0 ] || [ -z "$total" ]; then
    echo "!! $schema 第 $rep 轮失败（rc=$rc），见 $log" >&2
    tail -3 "$log" >&2
    return 1
  fi
  echo "$(date -Iseconds),$CASE_NAME,$FORMAT,$(basename "$schema"),$schema,$rep,$order,$rows,$total,$rps,$wall,$COMMIT_ROWS,$THREADS" >> "$CSV"
  printf '  r%-2s %-6s %-14s %8s 行/s\n' "$rep" "$order" "$schema" "$rps"
}

echo "交替 A/B 开始：a=$GROUP_A b=$GROUP_B reps=$REPS format=$FORMAT threads=$THREADS"
echo "  db=$DB_NAME  jar=$(basename "$JAR")  out=$OUT_DIR"

for r in $(seq 1 "$REPS"); do
  if [ $((r % 2)) -eq 1 ]; then
    run_group "$GROUP_A" "$r" "AB" || exit 1
    run_group "$GROUP_B" "$r" "AB" || exit 1
  else
    run_group "$GROUP_B" "$r" "BA" || exit 1
    run_group "$GROUP_A" "$r" "BA" || exit 1
  fi
done

echo ""
python3 - "$CSV" "$GROUP_A" "$GROUP_B" <<'PY'
import csv, statistics, sys
csv_path, a, b = sys.argv[1], sys.argv[2], sys.argv[3]
rows = list(csv.DictReader(open(csv_path)))
print(f"{'schema':<16}{'n':>4}{'median':>12}{'min':>10}{'max':>10}")
stats = {}
for s in (a, b):
    v = [int(r['rows_per_sec']) for r in rows if r['schema'] == s]
    if not v:
        continue
    stats[s] = (statistics.median(v), min(v), max(v), len(v))
    print(f"{s:<16}{len(v):>4}{statistics.median(v):>12.0f}{min(v):>10}{max(v):>10}")
if a in stats and b in stats:
    ma, mb = stats[a][0], stats[b][0]
    print(f"\n{b} / {a} = {mb/ma:.3f}x")
    # 判定：B 中位数 > A 中位数，且 B 最差一轮 > A 中位数
    if mb > ma and stats[b][1] > ma:
        print("判定：STABLE_WIN（B 最差一轮仍高于 A 中位数）")
    else:
        print("判定：NOT_STABLE（区间重叠或存在交叉）")
PY

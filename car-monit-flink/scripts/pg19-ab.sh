#!/usr/bin/env bash
# ============================================================================
# PG19 造数优化 A/B（baseline = HEAD jar，optimized = 当前工作树 jar）
#
# 同条件控制：
#   - 同一个 PG19 实例、同一套表、每轮 TRUNCATE；
#   - 同一 JVM 参数 -Xms1g -Xmx2g；
#   - 同一负载：300 万门架 + 8 表各 20 万，--days=90，--commit-rows=1000000；
#   - 组间交替执行（B/O 交叉），抵消磁盘与 checkpoint 漂移；
#   - 每组 5 轮，取中位数。
#
# 用法：./scripts/pg19-ab.sh [--reps 5]
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE_JAR="${BASE_JAR:-/workspace/ab-base-pg19/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
OPT_JAR="${OPT_JAR:-$ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
JAVA_BIN="${JAVA_BIN:-/opt/jdk/jdk-11.0.22+7/bin/java}"
PG19_CONTAINER="${PG19_CONTAINER:-car-monit-pg19}"
URL='jdbc:postgresql://127.0.0.1:5433/routechk2?currentSchema=jl_data01'
OUT_DIR="${OUT_DIR:-$ROOT/runtime-logs/pg19-ab}"
REPS=5

while [ $# -gt 0 ]; do
  case "$1" in
    --reps) REPS="$2"; shift 2;;
    --out) OUT_DIR="$2"; shift 2;;
    *) echo "未知参数: $1" >&2; exit 2;;
  esac
done

mkdir -p "$OUT_DIR"
CSV="$OUT_DIR/ab.csv"
echo "ts,label,threads,format,rep,rows,seconds,rows_per_sec" > "$CSV"

truncate_all() {
  docker exec -i "$PG19_CONTAINER" psql -U gaussdb -d routechk2 -q <<'SQL'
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

# $1=label $2=jar $3=threads $4=format(text|binary) $5=extra args $6=rep
run_one() {
  local label="$1" jar="$2" threads="$3" format="$4" extra="${5:-}" r="$6"
  local log rows secs rps
  truncate_all
  log="$OUT_DIR/${label}-r${r}.log"
  "$JAVA_BIN" -Xms1g -Xmx2g -jar "$jar" --mode=bulk \
    --jdbc-url="$URL" --jdbc-user=gaussdb --jdbc-password=gaussdb \
    --rows=200000 \
    --table-rows=gantry=3000000,fee=200000,enter=200000,exit=200000,prov=200000,station=200000,weight=200000,service=200000 \
    --threads="$threads" --days=90 --seed-trails=false --commit-rows=1000000 \
    --skip-analyze=true $extra > "$log" 2>&1
  rows=$(grep -o '总行数=[0-9]*' "$log" | tail -1 | cut -d= -f2)
  secs=$(grep -o '耗时=[0-9.]*s' "$log" | tail -1 | sed 's/[^0-9.]//g')
  rps=$(grep -o '吞吐=[0-9]* 行/s' "$log" | tail -1 | grep -o '[0-9]*')
  if [ -z "$rps" ]; then
    echo "  $label r$r FAILED" >&2
    tail -3 "$log" >&2
    return 1
  fi
  echo "$(date -Iseconds),$label,$threads,$format,$r,$rows,$secs,$rps" >> "$CSV"
  printf '  %-26s t=%s r%s: %s 行/s\n' "$label" "$threads" "$r" "$rps"
}

echo "PG19 A/B 开始：reps=$REPS"
echo "  baseline = $BASE_JAR"
echo "  optimized= $OPT_JAR"

# 交叉执行：每轮 B/O 交替，减少时间漂移
for ((r=1; r<=REPS; r++)); do
  run_one "baseline_text_t4" "$BASE_JAR" 4 text "" "$r"
  run_one "optimized_binary_t2" "$OPT_JAR" 2 binary "--copy-format=binary --end=2026-12-08T12:00:00+08:00" "$r"
  run_one "optimized_text_t2" "$OPT_JAR" 2 text "--copy-format=text --end=2026-12-08T12:00:00+08:00" "$r"
  run_one "baseline_text_t2" "$BASE_JAR" 2 text "" "$r"
done

echo "完成：$CSV"
python3 - "$CSV" <<'PY'
import csv,sys,statistics
from collections import defaultdict
rows=defaultdict(list)
with open(sys.argv[1]) as f:
    for r in csv.DictReader(f):
        rows[r['label']].append(int(r['rows_per_sec']))
print("\nlabel,median,min,max,n")
for k,v in rows.items():
    print(f"{k},{statistics.median(v):.0f},{min(v)},{max(v)},{len(v)}")
PY

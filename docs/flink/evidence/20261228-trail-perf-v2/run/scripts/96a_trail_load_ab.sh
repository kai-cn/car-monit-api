#!/usr/bin/env bash
# 2026-12-28 trail_fitting 2 亿造数优化 A/B（20M/组，独立库 traffic_ab，不动主库基线）
# 对比：普通父表 COPY（minimal WAL） vs 分区 leaf 直写 COPY FREEZE（单事务零 WAL）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SIM="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261228-trail-perf-v2/run}"
ROWS="${ROWS:-20000000}"
export PGPASSWORD=pg-test-2026
mkdir -p "$OUT/logs/load-ab"
CSV="$OUT/logs/load-ab/summary.csv"
echo "case,threads,commit_rows,freeze,flush_bytes,rows,elapsed_s,rows_per_sec,wal_mb,cpu_pct,rss_kb" > "$CSV"

psql_ab() { psql -h 127.0.0.1 -p 5433 -U postgres -d traffic_ab "$@"; }

run_case() {
  local name="$1" threads="$2" commit="$3" freeze="$4" flush="$5"
  local extra=()
  if [ "$freeze" = "1" ]; then
    extra+=(--freeze=true --freeze-pipeline=true --trail-partition-freeze=true --commit-rows=0)
  else
    extra+=(--commit-rows="$commit")
  fi
  if [ -n "$flush" ]; then extra+=(--copy-flush-bytes="$flush"); fi

  SKIP_RESTART=1 WAL_MODE=minimal AB_DB=traffic_ab bash "$ROOT/deploy/repro/96_trail_ab_prep.sh" > "$OUT/logs/load-ab/$name-prep.log" 2>&1
  local wal0
  wal0=$(psql_ab -tAc "select wal_bytes from pg_stat_wal")
  local t0
  t0=$(date +%s)
  (cd "$ROOT/car-monit-flink" && /usr/bin/time -v /opt/jdks/jdk21/bin/java -Xmx2g -jar "$SIM" \
    --mode=bulk --opt2=true --tables=trail --seed-trails=true \
    --table-rows="trail=$ROWS" --rows="$ROWS" \
    --days=90 --end=2025-11-30T15:59:59Z \
    --threads="$threads" --vehicle-pool=200000 --copy-format=binary --skip-analyze=true \
    "${extra[@]}" \
    --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic_ab --jdbc-user=postgres --jdbc-password=pg-test-2026 \
    --schema=jl_data01) > "$OUT/logs/load-ab/$name.log" 2>&1
  local rc=$?
  local t1
  t1=$(date +%s)
  local elapsed=$((t1-t0))
  local wal_mb
  wal_mb=$(psql_ab -tAc "select round((wal_bytes-$wal0)/1048576.0,1) from pg_stat_wal")
  local rows
  rows=$(psql_ab -tAc "select count(*) from jl_data01.zdata_trail_fitting")
  local cpu rss
  cpu=$(grep "Percent of CPU" "$OUT/logs/load-ab/$name.log" | awk '{print $NF}')
  rss=$(grep "Maximum resident" "$OUT/logs/load-ab/$name.log" | awk '{print $NF}')
  if [ "$rc" != "0" ]; then
    echo "CASE $name FAILED rc=$rc" | tee -a "$OUT/logs/load-ab/failures.log"
    tail -20 "$OUT/logs/load-ab/$name.log" >> "$OUT/logs/load-ab/failures.log"
    return 1
  fi
  local rps
  rps=$(python3 -c "print(round($rows/$elapsed))")
  echo "$name,$threads,$commit,$freeze,${flush:-default},$rows,$elapsed,$rps,$wal_mb,$cpu,$rss" | tee -a "$CSV"
}

run_case "a-parent-t8-c20000"      8 20000 0 ""
run_case "b-parent-t8-c200000"     8 200000 0 ""
run_case "c-freeze-t4"             4 0 1 ""
run_case "d-freeze-t8"             8 0 1 ""
run_case "e-freeze-t8-flush4m"     8 0 1 4194304
echo "AB DONE" | tee "$OUT/logs/load-ab/DONE"

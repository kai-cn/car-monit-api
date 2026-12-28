#!/usr/bin/env bash
# trail 造数吞吐 A/B：threads × commit-rows（默认 500 万行/组，单组约 40s）
# 口径：每组先 TRUNCATE（保留分区、无任何二级索引），只测 COPY 写入段，不含索引构建。
# 用法：OUT_DIR=... bash deploy/repro/90a_trail_gen_ab.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SIM_JAR="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261227-opt2-200m-trail-perf/run}"
ROWS="${ROWS:-5000000}"
export PGPASSWORD=pg-test-2026
PSQL=(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1)
mkdir -p "$OUT/logs"
CSV="$OUT/logs/trail-gen-ab.csv"
echo "threads,commit_rows,rows,elapsed_s,rows_per_sec,cpu_pct" >"$CSV"

"${PSQL[@]}" -q -c "ALTER SYSTEM SET autovacuum = off;" -c "SELECT pg_reload_conf();" >/dev/null

for cfg in "4 200000" "8 200000" "12 200000" "16 200000" "8 50000" "8 500000"; do
  set -- $cfg; threads=$1; commit=$2
  "${PSQL[@]}" -q -c "TRUNCATE TABLE jl_data01.zdata_trail_fitting;"
  log="$OUT/logs/gen-ab-t${threads}-c${commit}.log"
  (cd "$ROOT/car-monit-flink" && /usr/bin/time -f "TIME_ELAPSED=%e CPU_PCT=%P" \
    /root/.sdkman/candidates/java/21.0.13.1.2-amzn/bin/java -Xmx2g \
    -jar "$SIM_JAR" --mode=bulk --opt2=true --tables=trail --seed-trails=true \
    --table-rows="trail=$ROWS" --rows="$ROWS" --days=90 --end=2025-11-30T15:59:59Z \
    --threads="$threads" --vehicle-pool=200000 --copy-format=binary --commit-rows="$commit" --skip-analyze=true \
    --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user=postgres --jdbc-password=pg-test-2026 \
    --schema=jl_data01) >"$log" 2>&1
  elapsed=$(grep -oE "写入耗时=[0-9.]+s" "$log" | head -1 | grep -oE "[0-9.]+")
  rps=$(grep -oE "写入吞吐=[0-9]+" "$log" | head -1 | grep -oE "[0-9]+")
  cpu=$(grep -oE "CPU_PCT=[0-9]+%" "$log" | head -1 | grep -oE "[0-9]+")
  echo "threads=$threads commit=$commit rows=$ROWS elapsed=${elapsed}s rps=$rps cpu=${cpu}%"
  echo "$threads,$commit,$ROWS,$elapsed,$rps,$cpu" >>"$CSV"
done
echo "[90a_trail_gen_ab] DONE -> $CSV"

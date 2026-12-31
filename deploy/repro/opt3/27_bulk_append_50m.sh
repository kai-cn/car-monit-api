#!/usr/bin/env bash
# 27_bulk_append_50m.sh — 用 flink-trail-simulator BulkDataGenerator 将三表【追加】到指定目标行数（默认 5000 万）
# 绝不 TRUNCATE 目标表、绝不删改已有行；按当前精确行数计算本次新增 delta（--resume=false 时 table-rows 为本次新增量）。
# 目标表：门架牌识 snapshot、门架交易 fee（含 fee_ext 1:1）、车辆历史轨迹 trail（zdata_trail_fitting 父表，按 entime 路由月分区）。
# 可选环境变量：TARGET_ROWS(50000000) SEED(20261272) THREADS(4) DAYS(90) END_UTC(2025-11-30T15:59:59Z) OUT_DIR(...)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5433}"
PGDB="${PGDB:-traffic}"
PGUSER="${PGUSER:-postgres}"
PSQL=(psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDB" -v ON_ERROR_STOP=1 -At)

TARGET_ROWS="${TARGET_ROWS:-50000000}"
SEED="${SEED:-20261272}"
THREADS="${THREADS:-4}"
DAYS="${DAYS:-90}"
END_UTC="${END_UTC:-2025-11-30T15:59:59Z}"
OUT_DIR="${OUT_DIR:-$ROOT/docs/flink/evidence/20261231-opt3-10m-50m/bulk-append-50m}"
mkdir -p "$OUT_DIR/logs"
LOG="$OUT_DIR/logs/27_bulk_append.log"
exec > >(tee -a "$LOG") 2>&1

echo "=== [27] 50M 追加开始 $(date '+%F %T') target=$TARGET_ROWS seed=$SEED ==="

JAVA_BIN="${JAVA_BIN:-/usr/lib/jvm/java-21-openjdk-amd64/bin/java}"
if [ ! -x "$JAVA_BIN" ]; then JAVA_BIN="$(command -v java)"; fi
SIM_JAR="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
if [ ! -f "$SIM_JAR" ]; then
  echo "缺少模拟器 fat jar: $SIM_JAR，请先执行 mvn -pl flink-trail-simulator -am package" >&2
  exit 1
fi

# 确保目标窗口对应月分区存在（ensure_trail_partition_month 幂等），pdefault 兜底
for m in 2025-09-01 2025-10-01 2025-11-01; do
  "${PSQL[@]}" -c "SELECT jl_data01.ensure_trail_partition_month('$m');" >/dev/null
done

CUR_SNAP=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode")
CUR_FEE=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01")
CUR_FEEXT=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext")
CUR_TRAIL=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting")
echo "追加前精确行数: snapshot=$CUR_SNAP fee=$CUR_FEE fee_ext=$CUR_FEEXT trail=$CUR_TRAIL"

DELTA_SNAP=$(( TARGET_ROWS - CUR_SNAP ))
DELTA_FEE=$(( TARGET_ROWS - CUR_FEE ))
DELTA_FEEXT=$(( TARGET_ROWS - CUR_FEEXT ))
DELTA_TRAIL=$(( TARGET_ROWS - CUR_TRAIL ))
echo "本次需新增: gantry=$DELTA_SNAP fee=$DELTA_FEE fee_ext=$DELTA_FEEXT trail=$DELTA_TRAIL"
for v in "$DELTA_SNAP" "$DELTA_FEE" "$DELTA_FEEXT" "$DELTA_TRAIL"; do
  if [ "$v" -le 0 ]; then
    echo "存在目标表行数已达到或超过 $TARGET_ROWS，本脚本只追加不删表，请人工确认后再执行。" >&2
    exit 2
  fi
done

# 造数期间关闭 autovacuum 减少 COPY/WAL 争抢；退出时无论成功失败均恢复 autovacuum
restore_autovacuum() {
  "${PSQL[@]}" -c "ALTER SYSTEM SET autovacuum = on; SELECT pg_reload_conf();" >/dev/null 2>&1 || true
}
trap restore_autovacuum EXIT
"${PSQL[@]}" -c "ALTER SYSTEM SET autovacuum = off; SELECT pg_reload_conf();" >/dev/null

(cd "$ROOT/car-monit-flink" && "$JAVA_BIN" -Xms512m -Xmx2048m -XX:ActiveProcessorCount="$THREADS" \
  -jar "$SIM_JAR" \
  --mode=bulk --opt2=true --tables=gantry,fee --seed-trails=true \
  --table-rows="gantry=$DELTA_SNAP,fee=$DELTA_FEE,trail=$DELTA_TRAIL,fee_ext=$DELTA_FEEXT" \
  --rows="$TARGET_ROWS" --days="$DAYS" --end="$END_UTC" \
  --threads="$THREADS" --vehicle-pool=200000 --copy-format=binary \
  --commit-rows=200000 --skip-analyze=true --bulk-index-mode=false --freeze=false \
  --seed="$SEED" \
  --jdbc-url="jdbc:postgresql://$PGHOST:$PGPORT/$PGDB" \
  --jdbc-user="$PGUSER" --jdbc-password="$PGPASSWORD" --schema=jl_data01) \
  2>&1 | tee "$OUT_DIR/logs/bulk-generate-$SEED.log"

restore_autovacuum
trap - EXIT

echo "=== [27] 写入完成，复核精确行数 $(date '+%F %T') ==="
"${PSQL[@]}" -F '|' -c "
SELECT 'snapshot', count(*), min(snapshottime), max(snapshottime) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
UNION ALL
SELECT 'fee', count(*), min(transtime), max(transtime) FROM jl_data01.ods_lwzxsfsj_fee_records_01
UNION ALL
SELECT 'fee_ext', count(*), NULL, NULL FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext
UNION ALL
SELECT 'trail', count(*), min(extime), max(extime) FROM jl_data01.zdata_trail_fitting;
" | tee "$OUT_DIR/post_append_counts.txt"

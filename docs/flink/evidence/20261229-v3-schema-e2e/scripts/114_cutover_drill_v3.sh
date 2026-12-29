#!/usr/bin/env bash
# ============================================================================
# 07/08 带数据切读演练（新 schema）
#
# 目的：05_migration_verify 里「读路径与 v3 行数一致」是切读瞬间的不变量。
#       空库建好 v3 再直接往 v3 造数，会让该检查恒 FAIL；本脚本用真实数据走一遍
#       07→08 完整流程：
#         ① 数据先落回旧表（v1 读路径）
#         ② backfill_trail_v3(1) 按天回填到 v3（幂等、可断点续跑）
#         ③ cutover_trail_v3() 校验行数/校验和/cid 集合后重命名切读
#         ④ 复跑 05_migration_verify 15 项（含 read_path_row_count）
# 用法：bash deploy/repro/114_cutover_drill_v3.sh [schema]
# ============================================================================
set -euo pipefail
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
DST="${1:-${DST_SCHEMA:-jl_e2e_v3}}"
ROOT="${ROOT:-/mnt/d/work/IdeaProjects/car-monit-api}"
EV="$ROOT/docs/flink/evidence/20261229-v3-schema-e2e"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
OUT="$EV/results/06_cutover_drill_${DST}.txt"
mkdir -p "$EV/results"

COLS="big_id, extime, entime, en_station_id, ex_station_id, en_lane_id, ex_lane_id, en_axle_count, \
en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type, en_weight, ex_weight, \
trail_type, point_count, plate, trailpoints_bin, cid, version_no, updated_at"

{
  echo "== 07/08 带数据切读演练（$DST）$(date -Iseconds) =="
  partkey=$(psql "$PG" -Atc "select pg_get_partkeydef('$DST.zdata_trail_fitting'::regclass)")
  echo "-- 当前读路径分区键: $partkey"
  if echo "$partkey" | grep -q entime; then
    echo "-- 1) 当前已是 v3，先 rollback_trail_v3() 回到旧表"
    psql "$PG" -Atc "select $DST.rollback_trail_v3()"
  else
    echo "-- 1) 当前已是旧表读路径（跳过 rollback）"
  fi
  psql "$PG" -Atc "select 'v1='||(select count(*) from $DST.zdata_trail_fitting)||', v3='||(select count(*) from $DST.zdata_trail_fitting_v3)"

  echo "-- 2) 把数据放回旧表（模拟存量在 v1）"
  psql "$PG" -q -c "INSERT INTO $DST.zdata_trail_fitting ($COLS) SELECT $COLS FROM $DST.zdata_trail_fitting_v3"
  psql "$PG" -Atc "select 'v1_after_copy='||count(*) from $DST.zdata_trail_fitting"

  echo "-- 3) TRUNCATE v3 后按天回填（backfill_trail_v3(1)）"
  psql "$PG" -q -c "TRUNCATE $DST.zdata_trail_fitting_v3"
  psql "$PG" -Atc "select 'backfill_rows='||$DST.backfill_trail_v3(1)"

  echo "-- 4) cutover_trail_v3() 校验后切读"
  psql "$PG" -Atc "select $DST.cutover_trail_v3()"
  psql "$PG" -Atc "select 'after_cutover: read_path='||(select count(*) from $DST.zdata_trail_fitting)||', v1='||(select count(*) from $DST.zdata_trail_fitting_v1)"
} 2>&1 | tee "$OUT"

echo "== 复跑迁移校验 15 项 ==" | tee -a "$OUT"
set +e
bash "$ROOT/deploy/repro/113_migration_verify_v3.sh" "$DST" 2>&1 | tee -a "$OUT"
code=${PIPESTATUS[0]}
echo "verify exit=$code" | tee -a "$OUT"
exit 0

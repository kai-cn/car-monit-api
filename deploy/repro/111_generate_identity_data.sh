#!/usr/bin/env bash
# ============================================================================
# 新 schema（默认 jl_e2e_v3）造数：1 万轨迹 + 8 张流水表，用 68/69 新实现
#   - codec v3（8 态）、cid=md5(plateKey|最早点 sourceKey)、pointUuid=sourceKey
#   - 轨迹行写 version_no=1（首次发布），entime 月分区
# 用法：bash deploy/repro/111_generate_identity_data.sh [schema] [trails]
# ============================================================================
set -euo pipefail

export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
DST="${1:-${DST_SCHEMA:-jl_e2e_v3}}"
TRAILS="${2:-10000}"
ROOT="${ROOT:-/mnt/d/work/IdeaProjects/car-monit-api}"
EV="$ROOT/docs/flink/evidence/20261229-v3-schema-e2e"
JAVA="${JAVA_HOME:-/usr/lib/jvm/java-21}/bin/java"
JAR="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
mkdir -p "$EV/logs" "$EV/results" "$EV/scripts"
LOG="$EV/logs/02_generate_${DST}.log"

[ -f "$JAR" ] || { echo "缺少 $JAR，先 mvn package" >&2; exit 2; }

echo "== 造数到 $DST（轨迹 $TRAILS 条）$(date -Iseconds) ==" | tee "$LOG"

# 预建 v3 月分区（现在是 entime 月分区；默认分区兜底）
for m in 2026-09-01 2026-10-01 2026-11-01 2026-12-01 2027-01-01; do
  psql "$PG" -Atc "select $DST.ensure_trail_partition_month('$m'::date)" >/dev/null
done
echo "月分区: $(psql "$PG" -Atc "select count(*) from pg_inherits i join pg_class p on p.oid=i.inhparent join pg_namespace n on n.oid=p.relnamespace where n.nspname='$DST' and p.relname='zdata_trail_fitting'")" | tee -a "$LOG"

# 清空（仅本验收 schema，可重复执行）
psql "$PG" -v ON_ERROR_STOP=1 -q -c "TRUNCATE $DST.zdata_trail_fitting, $DST.zdata_trail_fitting_patch, $DST.zdata_trail_cid_anchor, \
$DST.ods_rt_szdn_snapshot_flow_addcode, $DST.ods_rt_szdn_snapshot_flow_provcapture_addcode, \
$DST.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext, $DST.ods_rt_szdn_snapshot_flow_stationcapture_addcode, \
$DST.ods_cxzt_fwqclls, $DST.ods_szdn_province_border_vehicle_weight_newstructure, \
$DST.ods_lwzxsfsj_fee_records_01, $DST.ods_lwzxsfsj_fee_records_01_ext, \
$DST.ods_lwzxsfsj_fee_station_enter_01, $DST.ods_lwzxsfsj_fee_station_enter_01_ext, \
$DST.ods_lwzxsfsj_fee_station_exit_01, $DST.ods_lwzxsfsj_fee_station_exit_01_ext, $DST.search_sync_outbox"

cd "$ROOT/car-monit-flink"
"$JAVA" -Xmx3g -jar "$JAR" \
  --mode=bulk --opt2=true \
  --tables=gantry,prov,station,service,weight,fee,enter,exit \
  --rows="$TRAILS" \
  --table-rows=gantry=120000,prov=60000,station=20000,service=3000,weight=5000,fee=100000,enter=15000,exit=15000,trail="$TRAILS" \
  --seed-trails=true --days=90 --end=2026-12-28T00:00:00Z \
  --threads=4 --vehicle-pool=200 --copy-format=binary --commit-rows=0 --skip-analyze=true \
  --jdbc-url="jdbc:postgresql://127.0.0.1:${PGPORT:-5433}/traffic" \
  --jdbc-user="${PGUSER:-postgres}" --jdbc-password="$PGPASSWORD" \
  --schema="$DST" >>"$LOG" 2>&1

echo "== 行数 ==" | tee -a "$LOG"
psql "$PG" -c "select 'trail' t, count(*) rows, min(entime) t_min, max(extime) t_max, count(distinct cid) cids from $DST.zdata_trail_fitting
 union all select 'fee', count(*), min(entime), max(entime), count(distinct cid) from $DST.ods_lwzxsfsj_fee_records_01
 union all select 'enter', count(*), min(entime), max(entime), count(distinct cid) from $DST.ods_lwzxsfsj_fee_station_enter_01
 union all select 'exit', count(*), min(entime), max(extime), count(distinct cid) from $DST.ods_lwzxsfsj_fee_station_exit_01
 union all select 'gantry', count(*), min(snapshottime), max(snapshottime), count(distinct datauuid) from $DST.ods_rt_szdn_snapshot_flow_addcode
 union all select 'prov', count(*), min(headcapturetime), max(headcapturetime), count(distinct datauuid) from $DST.ods_rt_szdn_snapshot_flow_provcapture_addcode
 union all select 'station', count(*), min(snapshottime), max(snapshottime), count(distinct datauuid) from $DST.ods_rt_szdn_snapshot_flow_stationcapture_addcode
 union all select 'weight', count(*), min(check_time), max(check_time), count(distinct datauuid) from $DST.ods_szdn_province_border_vehicle_weight_newstructure
 union all select 'service', count(*), min(crosstime), max(crosstime), count(distinct datauuid) from $DST.ods_cxzt_fwqclls" | tee -a "$LOG"

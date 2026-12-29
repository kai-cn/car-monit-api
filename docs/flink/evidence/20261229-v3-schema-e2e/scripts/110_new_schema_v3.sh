#!/usr/bin/env bash
# ============================================================================
# 新 schema 全链路验收：按 68/69 号落地的新实现重建一个干净 schema
#
# 做什么：
#   1) 新建空 schema（默认 jl_e2e_v3），从 jl_data01 拷贝维表/字典数据与事实表结构；
#   2) 依次执行迁移链 05-identity-v3 → 06-cid-uuid → 07-trail-v3 → 08-cutover-v3 → 09-runtime-helpers
#      （脚本里的 jl_data01 前缀统一替换成新 schema），得到 v3 终态：
#      fee 三表 cid uuid、轨迹 cid uuid、entime 月分区当前表、version_no/updated_at、
#      patch 增量表、cid 锚点表、v3 解码函数、切读完成（旧表保留为 zdata_trail_fitting_v1）；
#   3) 打印终态结构断言，供报告引用。
#
# 用法：bash deploy/repro/110_new_schema_v3.sh [schema名]
# ============================================================================
set -euo pipefail

export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
SRC="${SRC_SCHEMA:-jl_data01}"
DST="${1:-${DST_SCHEMA:-jl_e2e_v3}}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DDL="$HERE/../../car-monit-flink/deploy/sql/opt2"
WORK="${WORK:-/tmp/new-schema-v3}"
mkdir -p "$WORK"
LOG="$WORK/110_new_schema_${DST}.log"
: > "$LOG"

log() { echo "$@" | tee -a "$LOG"; }

log "== 新 schema 验收库：$DST（源库 $SRC） $(date -Iseconds) =="

# ---------------------------------------------------------------------------
# 1) 建空 schema + 拷贝维表（含数据）与事实表（仅结构）
# ---------------------------------------------------------------------------
psql "$PG" -v ON_ERROR_STOP=1 -q -c "DROP SCHEMA IF EXISTS $DST CASCADE" -c "CREATE SCHEMA $DST"
log "已新建空 schema $DST"

DICT_TABLES="zdata_location_dict ods_szdn_gantry ods_szdn_gantry_ip ods_szdn_section ods_szdn_toll \
ods_szdn_toll_station_ip ods_szdn_service dim_toll dim_location dim_gantry dim_section dim_road \
dim_service_area dim_plate_color dim_org dim_obu opt2_code_map"
FACT_TABLES="ods_rt_szdn_snapshot_flow_addcode ods_rt_szdn_snapshot_flow_provcapture_addcode \
ods_rt_szdn_snapshot_flow_provcapture_addcode_ext ods_rt_szdn_snapshot_flow_stationcapture_addcode \
ods_cxzt_fwqclls ods_szdn_province_border_vehicle_weight_newstructure \
ods_lwzxsfsj_fee_records_01 ods_lwzxsfsj_fee_records_01_ext \
ods_lwzxsfsj_fee_station_enter_01 ods_lwzxsfsj_fee_station_enter_01_ext \
ods_lwzxsfsj_fee_station_exit_01 ods_lwzxsfsj_fee_station_exit_01_ext \
zdata_trail_fitting search_sync_outbox"

for t in $DICT_TABLES; do
  psql "$PG" -v ON_ERROR_STOP=1 -q -c "CREATE TABLE $DST.$t (LIKE $SRC.$t INCLUDING ALL)" \
                                  -c "INSERT INTO $DST.$t SELECT * FROM $SRC.$t"
done
for t in $FACT_TABLES; do
  psql "$PG" -v ON_ERROR_STOP=1 -q -c "CREATE TABLE $DST.$t (LIKE $SRC.$t INCLUDING ALL)"
done
log "维表(带数据): $(echo $DICT_TABLES | wc -w) 张；事实表(仅结构): $(echo $FACT_TABLES | wc -w) 张"
psql "$PG" -Atc "select 'dim_location='||count(*) from $DST.dim_location" | tee -a "$LOG"

# ---------------------------------------------------------------------------
# 2) 迁移链 05 → 09（schema 前缀替换）
# ---------------------------------------------------------------------------
for f in 05-identity-v3.sql 06-cid-uuid.sql 07-trail-v3.sql 08-cutover-v3.sql 09-runtime-helpers.sql; do
  sed "s/jl_data01/$DST/g" "$DDL/$f" > "$WORK/$DST-$f"
  psql "$PG" -q -v ON_ERROR_STOP=1 -f "$WORK/$DST-$f" >>"$WORK/${f%.sql}.out" 2>&1
  log "已应用 $f"
done

# ---------------------------------------------------------------------------
# 3) 终态断言
# ---------------------------------------------------------------------------
{
  echo "--- 表清单 ---"
  psql "$PG" -Atc "select relname from pg_class c join pg_namespace n on n.oid=c.relnamespace
                    where n.nspname='$DST' and c.relkind='r' and relname in
                    ('zdata_trail_fitting','zdata_trail_fitting_v1','zdata_trail_fitting_patch','zdata_trail_cid_anchor')
                    order by 1"
  echo "--- cid 列类型 ---"
  psql "$PG" -Atc "select table_name||'.cid='||data_type from information_schema.columns
                    where table_schema='$DST' and column_name='cid' order by 1"
  echo "--- 当前轨迹表定义（前 30 行）---"
  psql "$PG" -c "\d $DST.zdata_trail_fitting" | head -32
  echo "--- patch / anchor 分区 ---"
  psql "$PG" -Atc "select count(*) from pg_inherits i join pg_class c on c.oid=i.inhrelid
                    join pg_class p on p.oid=i.inhparent
                    where p.relname='zdata_trail_fitting_patch'"
  echo "--- 迁移记录 ---"
  psql "$PG" -Atc "select version||' '||to_char(applied_at,'YYYY-MM-DD HH24:MI') from $DST.schema_migration_log order by version"
  echo "--- v3 解码函数冒烟（1 个 v3 空串）---"
  psql "$PG" -Atc "select $DST.opt2_trailpoints_json('\x0300'::bytea, '湘GKCWL4')"
} 2>&1 | tee -a "$LOG"

log "== 完成：$DST =="

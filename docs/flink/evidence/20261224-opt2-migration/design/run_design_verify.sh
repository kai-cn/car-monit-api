#!/usr/bin/env bash
# 在隔离验证库 opt2_design 从零复现重设计迁移 + 校验 + 切名 + 注释 + 体积统计
set -euo pipefail
export PGPASSWORD=pg-test-2026 PGCLIENTENCODING=UTF8
PSQL="psql -h 127.0.0.1 -p 5433 -U postgres -v ON_ERROR_STOP=1"
REPO=/mnt/d/work/IdeaProjects/car-monit-api
EV=$REPO/docs/flink/evidence/20261224-opt2-migration
SQLDIR=$REPO/pro-business-api/src/main/resources/sql/opt2

docker exec cmt-pg18 psql -U postgres -c "DROP DATABASE IF EXISTS opt2_design" >/dev/null
docker exec cmt-pg18 psql -U postgres -c "CREATE DATABASE opt2_design" >/dev/null
$PSQL -d opt2_design -c "CREATE SCHEMA jl_data01" >/dev/null
$PSQL -d opt2_design -q -f $EV/scripts/00_pg18_compat_shim.sql
$PSQL -d opt2_design -q -f $REPO/docs/jl_data01-26-11-30.sql > $EV/design/01_restore.log 2>&1
echo "restore_err=$(grep -c 'ERROR:' $EV/design/01_restore.log || true)"

cd $SQLDIR
export PGDATABASE=opt2_design
python3 migrate_opt2.py | tee $EV/design/02_migrate.log
python3 validate_opt2.py > $EV/design/validation_report.json
echo "validation_saved"
python3 cutover_smoke.py > $EV/design/cutover_smoke_report.json
echo "cutover_smoke_saved"

psql -h 127.0.0.1 -p 5433 -U postgres -d opt2_design -v ON_ERROR_STOP=1 -f $EV/scripts/verify_column_comments.sql > $EV/design/column_comments_verify.txt

psql -h 127.0.0.1 -p 5433 -U postgres -d opt2_design -v ON_ERROR_STOP=1 -f - <<'SQL' > $EV/design/storage_compare.txt
\pset pager off
SET search_path TO jl_data01;
\echo '== 1. main opt2 tables =='
SELECT c.relname,
       (SELECT count(*) FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped) AS cols,
       pg_size_pretty(pg_relation_size(c.oid)) AS heap,
       pg_size_pretty(pg_indexes_size(c.oid)) AS idx,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS total
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='jl_data01' AND c.relkind='r'
  AND (c.relname IN ('ods_rt_szdn_snapshot_flow_addcode','ods_rt_szdn_snapshot_flow_provcapture_addcode',
       'ods_rt_szdn_snapshot_flow_stationcapture_addcode','ods_lwzxsfsj_fee_records_01',
       'ods_lwzxsfsj_fee_station_enter_01','ods_lwzxsfsj_fee_station_exit_01',
       'ods_szdn_province_border_vehicle_weight_newstructure','ods_cxzt_fwqclls',
       'search_sync_outbox','ods_raw_event_archive') OR c.relname LIKE '%_ext')
ORDER BY c.relname;

\echo '== 2. totals =='
SELECT 'opt2_main_nontrail_bytes' AS k, sum(pg_total_relation_size(c.oid))::bigint AS v
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='jl_data01' AND c.relkind='r' AND c.relname IN (
 'ods_rt_szdn_snapshot_flow_addcode','ods_rt_szdn_snapshot_flow_provcapture_addcode',
 'ods_rt_szdn_snapshot_flow_stationcapture_addcode','ods_lwzxsfsj_fee_records_01',
 'ods_lwzxsfsj_fee_station_enter_01','ods_lwzxsfsj_fee_station_exit_01',
 'ods_szdn_province_border_vehicle_weight_newstructure','ods_cxzt_fwqclls','search_sync_outbox','ods_raw_event_archive')
UNION ALL SELECT 'opt2_ext_bytes', sum(pg_total_relation_size(c.oid)) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='jl_data01' AND c.relkind='r' AND c.relname LIKE '%_ext'
UNION ALL SELECT 'opt2_trail_partitions_bytes', sum(pg_total_relation_size(inhrelid)) FROM pg_inherits WHERE inhparent='jl_data01.zdata_trail_fitting'::regclass
UNION ALL SELECT 'legacy_10_tables_bytes', sum(pg_total_relation_size(c.oid)) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='jl_data01' AND c.relkind='r' AND c.relname LIKE '%_legacy'
ORDER BY 1;

\echo '== 3. row counts main+ext =='
SELECT 'prov_ext' t, count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext
UNION ALL SELECT 'fee_ext', count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext
UNION ALL SELECT 'enter_ext', count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext
UNION ALL SELECT 'exit_ext', count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext ORDER BY 1;

\echo '== 4. progress =='
SELECT * FROM jl_data01.opt2_migration_progress ORDER BY 1;
SQL
echo "storage_saved"

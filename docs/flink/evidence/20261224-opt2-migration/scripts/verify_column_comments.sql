\pset pager off
SET search_path TO jl_data01;

\echo '== 1. opt2 表字段注释覆盖率（11 张 opt2 表 + 8 张 dim_* + 6 张 opt2_* 元数据） =='
SELECT c.relname AS table_name,
       count(*) AS total_cols,
       count(col_description(c.oid, a.attnum)) AS commented_cols,
       count(*) - count(col_description(c.oid, a.attnum)) AS missing_cols
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
JOIN pg_attribute a ON a.attrelid = c.oid
WHERE n.nspname = 'jl_data01'
  AND c.relkind IN ('r', 'p')
  AND a.attnum > 0 AND NOT a.attisdropped
  AND (c.relname IN (
        'ods_rt_szdn_snapshot_flow_addcode','ods_rt_szdn_snapshot_flow_provcapture_addcode',
        'ods_rt_szdn_snapshot_flow_stationcapture_addcode','ods_lwzxsfsj_fee_records_01',
        'ods_lwzxsfsj_fee_station_enter_01','ods_lwzxsfsj_fee_station_exit_01',
        'ods_szdn_province_border_vehicle_weight_newstructure','ods_cxzt_fwqclls',
        'zdata_trail_fitting','search_sync_outbox','ods_raw_event_archive')
    OR c.relname LIKE 'dim_%' OR c.relname LIKE 'opt2_%' OR c.relname LIKE '%_ext')
GROUP BY c.relname
ORDER BY c.relname;

\echo '== 2. 分区表列注释同步抽查（zdata_trail_fitting_p20251001） =='
SELECT count(*) AS total_cols,
       count(col_description(c.oid, a.attnum)) AS commented_cols,
       count(*) - count(col_description(c.oid, a.attnum)) AS missing_cols
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
JOIN pg_attribute a ON a.attrelid = c.oid
WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_p20251001'
  AND a.attnum > 0 AND NOT a.attisdropped;

\echo '== 3. 表注释覆盖率 =='
SELECT count(*) AS tables_total,
       count(obj_description(c.oid, 'pg_class')) AS tables_with_comment
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'jl_data01' AND c.relkind IN ('r','p')
  AND (c.relname IN (
        'ods_rt_szdn_snapshot_flow_addcode','ods_rt_szdn_snapshot_flow_provcapture_addcode',
        'ods_rt_szdn_snapshot_flow_stationcapture_addcode','ods_lwzxsfsj_fee_records_01',
        'ods_lwzxsfsj_fee_station_enter_01','ods_lwzxsfsj_fee_station_exit_01',
        'ods_szdn_province_border_vehicle_weight_newstructure','ods_cxzt_fwqclls',
        'zdata_trail_fitting','search_sync_outbox','ods_raw_event_archive')
    OR c.relname LIKE 'dim_%' OR c.relname LIKE 'opt2_%' OR c.relname LIKE '%_ext');

\echo '== 4. 注释样例（addcode / trail / fee / outbox） =='
SELECT a.attname, col_description(c.oid, a.attnum) AS comment
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_attribute a ON a.attrelid=c.oid
WHERE n.nspname='jl_data01' AND c.relname='zdata_trail_fitting' AND a.attnum>0 AND NOT a.attisdropped
ORDER BY a.attnum;

SELECT a.attname, col_description(c.oid, a.attnum) AS comment
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_attribute a ON a.attrelid=c.oid
WHERE n.nspname='jl_data01' AND c.relname='search_sync_outbox' AND a.attnum>0 AND NOT a.attisdropped
ORDER BY a.attnum;

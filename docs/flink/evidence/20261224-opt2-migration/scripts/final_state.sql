\pset pager off
SET search_path TO jl_data01;
\echo '== 1. final table inventory (base opt2 + dim + metadata) =='
SELECT c.relname,
       CASE c.relkind WHEN 'p' THEN 'partitioned' WHEN 'r' THEN 'table' ELSE c.relkind::text END AS kind,
       (SELECT count(*) FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped) AS cols,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS total_size
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'jl_data01'
  AND (c.relname IN ('ods_rt_szdn_snapshot_flow_addcode','ods_rt_szdn_snapshot_flow_provcapture_addcode',
       'ods_rt_szdn_snapshot_flow_stationcapture_addcode','ods_lwzxsfsj_fee_records_01',
       'ods_lwzxsfsj_fee_station_enter_01','ods_lwzxsfsj_fee_station_exit_01',
       'ods_szdn_province_border_vehicle_weight_newstructure','ods_cxzt_fwqclls',
       'zdata_trail_fitting','search_sync_outbox','ods_raw_event_archive')
    OR c.relname LIKE 'dim_%' OR c.relname LIKE 'opt2_%')
  AND c.relkind IN ('r','p')
ORDER BY c.relname;

\echo '== 2. row counts of base tables =='
SELECT 'ods_rt_szdn_snapshot_flow_addcode' AS tbl, count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
UNION ALL SELECT 'ods_rt_szdn_snapshot_flow_provcapture_addcode', count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode
UNION ALL SELECT 'ods_rt_szdn_snapshot_flow_stationcapture_addcode', count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode
UNION ALL SELECT 'ods_lwzxsfsj_fee_records_01', count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01
UNION ALL SELECT 'ods_lwzxsfsj_fee_station_enter_01', count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01
UNION ALL SELECT 'ods_lwzxsfsj_fee_station_exit_01', count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01
UNION ALL SELECT 'ods_szdn_province_border_vehicle_weight_newstructure', count(*) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure
UNION ALL SELECT 'ods_cxzt_fwqclls', count(*) FROM jl_data01.ods_cxzt_fwqclls
UNION ALL SELECT 'zdata_trail_fitting', count(*) FROM jl_data01.zdata_trail_fitting
UNION ALL SELECT 'search_sync_outbox', count(*) FROM jl_data01.search_sync_outbox
UNION ALL SELECT 'ods_raw_event_archive', count(*) FROM jl_data01.ods_raw_event_archive
ORDER BY 1;

\echo '== 3. trail partitions =='
SELECT count(*) AS trail_partitions,
       pg_size_pretty(sum(pg_total_relation_size(inhrelid))) AS trail_partitions_total_size
FROM pg_inherits WHERE inhparent = 'jl_data01.zdata_trail_fitting'::regclass;
SELECT min(extime), max(extime) FROM jl_data01.zdata_trail_fitting;

\echo '== 4. trail constraints / indexes =='
SELECT conname, contype, pg_get_constraintdef(oid) FROM pg_constraint WHERE conrelid='jl_data01.zdata_trail_fitting'::regclass ORDER BY conname;
SELECT indexname, indexdef FROM pg_indexes WHERE schemaname='jl_data01' AND tablename='zdata_trail_fitting' ORDER BY indexname;

\echo '== 5. snowflake decode range per table =='
SELECT 'addcode' AS tbl, count(*) AS rows, min(d.ts) AS min_ts, max(d.ts) AS max_ts,
       min(d.worker_id) AS min_worker, max(d.seq) AS max_seq
FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode t, LATERAL opt2_snowflake_decode(t.big_id) d
UNION ALL
SELECT 'outbox', count(*), min(d.ts), max(d.ts), min(d.worker_id), max(d.seq)
FROM jl_data01.search_sync_outbox t, LATERAL opt2_snowflake_decode(t.id) d
UNION ALL
SELECT 'trail', count(*), min(d.ts), max(d.ts), min(d.worker_id), max(d.seq)
FROM jl_data01.zdata_trail_fitting t, LATERAL opt2_snowflake_decode(t.big_id) d;

\echo '== 6. validation summary =='
SELECT passed, count(*) FROM jl_data01.opt2_validation_results GROUP BY 1 ORDER BY 1;
SELECT check_name, expected, actual FROM jl_data01.opt2_validation_results WHERE NOT passed;

\echo '== 7. unmapped / dirty data =='
SELECT table_name, column_name, raw_value, row_count, resolution FROM jl_data01.opt2_unmapped ORDER BY 1,2,4 DESC;

\echo '== 8. migration progress =='
SELECT * FROM jl_data01.opt2_migration_progress ORDER BY table_name;

\echo '== 9. dict / code_map counts =='
SELECT 'dim_road' t, count(*) FROM jl_data01.dim_road UNION ALL SELECT 'dim_section', count(*) FROM jl_data01.dim_section
UNION ALL SELECT 'dim_org', count(*) FROM jl_data01.dim_org UNION ALL SELECT 'dim_toll', count(*) FROM jl_data01.dim_toll
UNION ALL SELECT 'dim_gantry', count(*) FROM jl_data01.dim_gantry UNION ALL SELECT 'dim_service_area', count(*) FROM jl_data01.dim_service_area
UNION ALL SELECT 'dim_obu', count(*) FROM jl_data01.dim_obu UNION ALL SELECT 'dim_location', count(*) FROM jl_data01.dim_location ORDER BY 1;
SELECT domain, count(*) FROM jl_data01.opt2_code_map GROUP BY 1 ORDER BY 1;

\echo '== 10. legacy retained tables =='
SELECT relname, pg_size_pretty(pg_total_relation_size(c.oid)) AS size
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='jl_data01' AND relname LIKE '%_legacy' AND relkind='r' ORDER BY 1;

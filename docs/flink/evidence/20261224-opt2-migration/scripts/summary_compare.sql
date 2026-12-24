\pset pager off
SET search_path TO jl_data01;
SELECT 'opt2_base_total_bytes' AS k, sum(pg_total_relation_size(c.oid))::bigint AS v
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='jl_data01' AND c.relkind='r' AND c.relname IN (
 'ods_rt_szdn_snapshot_flow_addcode','ods_rt_szdn_snapshot_flow_provcapture_addcode',
 'ods_rt_szdn_snapshot_flow_stationcapture_addcode','ods_lwzxsfsj_fee_records_01',
 'ods_lwzxsfsj_fee_station_enter_01','ods_lwzxsfsj_fee_station_exit_01',
 'ods_szdn_province_border_vehicle_weight_newstructure','ods_cxzt_fwqclls',
 'search_sync_outbox','ods_raw_event_archive')
UNION ALL SELECT 'opt2_trail_partitions_bytes', sum(pg_total_relation_size(inhrelid)) FROM pg_inherits WHERE inhparent='jl_data01.zdata_trail_fitting'::regclass
UNION ALL SELECT 'legacy_total_bytes', sum(pg_total_relation_size(c.oid)) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='jl_data01' AND c.relkind='r' AND c.relname LIKE '%_legacy'
UNION ALL SELECT 'id_map_rows', count(*) FROM opt2_id_map
ORDER BY 1;

SELECT table_name, count(*) AS legacy_cols FROM information_schema.columns
WHERE table_schema='jl_data01' AND table_name LIKE '%_legacy' GROUP BY 1 ORDER BY 1;

SELECT c.relname, count(*) AS n_indexes FROM pg_index i JOIN pg_class c ON c.oid=i.indrelid JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='jl_data01' AND (c.relname IN ('ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01','zdata_trail_fitting','search_sync_outbox') ) GROUP BY 1 ORDER BY 1;

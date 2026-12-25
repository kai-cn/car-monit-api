\pset pager off
\pset format aligned
select table_name, string_agg(column_name, ',' order by ordinal_position) as cols
from information_schema.columns
where table_schema='jl_data01'
  and table_name in ('zdata_trail_fitting','ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01','search_sync_outbox_v2','search_sync_outbox','ods_raw_event_archive')
group by 1 order by 1;

select table_name from information_schema.tables where table_schema='jl_data01' and table_name like 'search_sync%';

select count(*) as trail_rows, max(extime) as max_extime, min(extime) as min_extime from jl_data01.zdata_trail_fitting;
select count(*) as snap_rows, max(snapshottime) as max_snap from jl_data01.ods_rt_szdn_snapshot_flow_addcode;

\pset pager off
\pset format aligned
\echo '== row counts after produce =='
select 'zdata_trail_fitting' as tbl, count(*) as rows, max(extime)::text as max_time from jl_data01.zdata_trail_fitting
union all select 'ods_rt_szdn_snapshot_flow_addcode', count(*), max(snapshottime)::text from jl_data01.ods_rt_szdn_snapshot_flow_addcode
union all select 'ods_lwzxsfsj_fee_records_01', count(*), max(consumetime)::text from jl_data01.ods_lwzxsfsj_fee_records_01
union all select 'ods_lwzxsfsj_fee_station_enter_01', count(*), max(entime)::text from jl_data01.ods_lwzxsfsj_fee_station_enter_01
union all select 'ods_lwzxsfsj_fee_station_exit_01', count(*), max(extime)::text from jl_data01.ods_lwzxsfsj_fee_station_exit_01
union all select 'ods_rt_szdn_snapshot_flow_stationcapture_addcode', count(*), max(snapshottime)::text from jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode
union all select 'ods_rt_szdn_snapshot_flow_provcapture_addcode', count(*), null::text from jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode
union all select 'ods_lwzxsfsj_fee_gantry_fusion_01', count(*), null::text from jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01
order by 1;

\echo '== new trail rows produced by simulator (extime >= 2026-12-24) =='
select count(*) as new_trails,
       count(*) filter (where envehicleid is null or envehicleid = '') as empty_plate,
       count(*) filter (where extollstationid is not null) as closed_trails,
       min(entime)::text as min_entime, max(extime)::text as max_extime
from jl_data01.zdata_trail_fitting
where extime >= '2026-12-24 00:00:00';

\echo '== sample new trails =='
select cid, envehicleid, entollstationname, extollstationname, trailtype,
       entime::text, extime::text,
       length(trailpoints) as trailpoints_len,
       case when left(trailpoints,1) = '[' then 'json' else 'other' end as codec
from jl_data01.zdata_trail_fitting
where extime >= '2026-12-24 00:00:00' and extollstationid is not null
order by extime desc limit 8;

\echo '== new snapshot rows =='
select count(*) as new_snap, count(distinct platenumber) as plates,
       min(snapshottime)::text as min_t, max(snapshottime)::text as max_t
from jl_data01.ods_rt_szdn_snapshot_flow_addcode
where snapshottime >= '2026-12-24 00:00:00';

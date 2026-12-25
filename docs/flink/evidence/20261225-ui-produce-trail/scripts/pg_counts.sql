\pset pager off
select 'zdata_trail_fitting' as tbl, count(*) as rows, max(extime)::text as max_time from jl_data01.zdata_trail_fitting
union all select 'ods_rt_szdn_snapshot_flow_addcode', count(*), max(snapshottime)::text from jl_data01.ods_rt_szdn_snapshot_flow_addcode
union all select 'ods_lwzxsfsj_fee_records_01', count(*), max(consumetime)::text from jl_data01.ods_lwzxsfsj_fee_records_01
union all select 'ods_lwzxsfsj_fee_station_enter_01', count(*), max(entime)::text from jl_data01.ods_lwzxsfsj_fee_station_enter_01
union all select 'ods_lwzxsfsj_fee_station_exit_01', count(*), max(extime)::text from jl_data01.ods_lwzxsfsj_fee_station_exit_01
union all select 'ods_rt_szdn_snapshot_flow_stationcapture_addcode', count(*), max(snapshottime)::text from jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode
union all select 'ods_rt_szdn_snapshot_flow_provcapture_addcode', count(*), null::text from jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode
union all select 'ods_lwzxsfsj_fee_gantry_fusion_01', count(*), null::text from jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01
order by 1;

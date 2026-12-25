\pset pager off
select platecolor, count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode where snapshottime >= '2026-12-25 00:00:00' group by 1 order by 2 desc;
select count(*), count(*) filter (where vehicleplate like '%\_1') as p1, count(*) filter (where fee > 0) as feepos from jl_data01.ods_lwzxsfsj_fee_records_01 where consumetime >= '2026-12-25 00:00:00';
select vehicleplate, fee, consumetime::text, gantryid from jl_data01.ods_lwzxsfsj_fee_records_01 where consumetime >= '2026-12-25 00:00:00' limit 5;
select trailtype, count(*) from jl_data01.zdata_trail_fitting where extime >= '2026-12-25 00:00:00' group by 1;
select envehicleid, entollstationname, extollstationname, trailtype from jl_data01.zdata_trail_fitting where extime >= '2026-12-25 00:00:00' and (entollstationname like '%门架%' or extollstationname like '%门架%') limit 5;

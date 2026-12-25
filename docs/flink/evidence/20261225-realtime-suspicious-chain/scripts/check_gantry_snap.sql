\pset pager off
\pset format aligned
select big_id, platenumber, gantrycode, gantryname, deviceid, deviceip, sectioncode, snapshottime::text, datauuid
from jl_data01.ods_rt_szdn_snapshot_flow_addcode
where platenumber = '浙FFBN8N' and snapshottime >= '2026-12-25'
order by snapshottime;
\echo '== snapshot rows with null gantrycode or deviceip (today) =='
select count(*) total, count(*) filter (where deviceip is null or deviceip='') null_ip, count(*) filter (where gantrycode is null or gantrycode='') null_gantry, count(*) filter (where deviceid is null or deviceid='') null_devid from jl_data01.ods_rt_szdn_snapshot_flow_addcode where snapshottime >= '2026-12-25';

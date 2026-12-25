\pset pager off
select count(*) filter (where gc > 3 and fr = 0) as full_block_trails,
       count(*) filter (where gc > 3 and fr > 0) as both_trails,
       count(*) as total
from (
  select cid,
         count(*) filter (where replace(elem::json->>'stateType','ZdTrails:','')='GantryCapture') as gc,
         count(*) filter (where replace(elem::json->>'stateType','ZdTrails:','')='FeeRecord') as fr
  from jl_data01.zdata_trail_fitting t, unnest(t.trailpoints) elem
  where t.extime >= '2026-12-25 00:00:00'
  group by cid
) x;
select state, cnt from (
  select replace(elem::json->>'stateType','ZdTrails:','') as state, count(*) cnt
  from jl_data01.zdata_trail_fitting t, unnest(t.trailpoints) elem
  where t.extime >= '2026-12-25 00:00:00'
  group by 1
) y order by cnt desc;
select is_virtual, count(*) from jl_data01.ods_szdn_gantry group by 1;
select data_type from information_schema.columns where table_schema='jl_data01' and table_name='ods_lwzxsfsj_fee_records_01' and column_name in ('consumetime','transtime');
select count(*) from jl_data01.ods_lwzxsfsj_fee_records_01 where transtime >= '2026-12-25 00:00:00';
select vehicleplate, fee, transtime::text from jl_data01.ods_lwzxsfsj_fee_records_01 where transtime >= '2026-12-25 00:00:00' limit 3;

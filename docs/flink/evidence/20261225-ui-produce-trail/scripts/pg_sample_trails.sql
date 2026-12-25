\pset pager off
select cid, envehicleid, entollstationname, extollstationname, trailtype,
       entime::text, extime::text,
       array_length(trailpoints, 1) as points,
       left(trailpoints[1], 160) as first_point
from jl_data01.zdata_trail_fitting
where extime >= '2026-12-24 00:00:00' and extollstationid is not null
order by extime desc limit 6;
select envehicleid, count(*) as trails, max(extime)::text as max_extime
from jl_data01.zdata_trail_fitting
where extime >= '2026-12-24 00:00:00' and extollstationid is not null
group by 1 order by trails desc, max_extime desc limit 10;

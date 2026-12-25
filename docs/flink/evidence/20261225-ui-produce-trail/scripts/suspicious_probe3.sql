\pset pager off
select count(*) as yellow_groups, count(*) filter (where no_fee) as no_fee_groups from (
  select s.platenumber, s.sectioncode, count(*) c,
         not exists (select 1 from jl_data01.ods_lwzxsfsj_fee_records_01 f
                     where f.vehicleplate like s.platenumber || '_%'
                       and f.transtime between min(s.snapshottime) and max(s.snapshottime)) as no_fee
  from jl_data01.ods_rt_szdn_snapshot_flow_addcode s
  where s.snapshottime >= '2026-12-25 00:00:00' and s.snapshottime <= '2026-12-25 23:59:59'
    and s.platecolor = '黄色'
  group by s.platenumber, s.sectioncode
  having count(*) >= 3
) x;
select s.platenumber, s.sectioncode, count(*) c
from jl_data01.ods_rt_szdn_snapshot_flow_addcode s
where s.snapshottime >= '2026-12-25 00:00:00' and s.platecolor = '黄色'
group by 1,2 having count(*) >= 3 order by c desc limit 10;

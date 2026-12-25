-- 检查今天抓拍分组数、路段/车牌是否对齐、窗口内交易匹配数、轴数差异
with snap as (
  select sectioncode, platenumber, snapshottime, gantrycode, cartypecode, cartype, platecolor
  from jl_data01.ods_rt_szdn_snapshot_flow_addcode
  where snapshottime >= '2026-12-25 00:00:00' and snapshottime <= '2026-12-25 23:59:59'
    and gantrycode is not null and gantrycode <> ''
),
grp as (
  select sectioncode, platenumber, count(*) cnt, min(snapshottime) st, max(snapshottime) et
  from snap group by 1,2 having count(*) >= 3
),
fee as (
  select g.section_code as fsec, split_part(t.vehicleplate, '_', 1) as fplate,
         t.transtime, t.fee, t.axlecount, t.gantryid
  from jl_data01.ods_lwzxsfsj_fee_records_01 t
  left join jl_data01.ods_szdn_gantry g on t.gantryid = g.gantry_code
  where t.transtime >= '2026-12-25 00:00:00' and t.transtime <= '2026-12-25 23:59:59'
)
select 'grp_total_ge3' as metric, count(*)::text as val from grp
union all
select 'grp_sec_missing_in_master', count(*)::text from grp gr where not exists (select 1 from jl_data01.ods_szdn_section s where s.section_code = gr.sectioncode)
union all
select 'grp_fsec_mismatch_for_same_gantry', count(*)::text from grp gr
  where exists (select 1 from snap s join fee f on f.gantryid = s.gantrycode where s.sectioncode = gr.sectioncode and s.platenumber = gr.platenumber and f.fsec is distinct from gr.sectioncode);

with snap as (
  select sectioncode, platenumber, snapshottime from jl_data01.ods_rt_szdn_snapshot_flow_addcode
  where snapshottime >= '2026-12-25 00:00:00' and snapshottime <= '2026-12-25 23:59:59' and gantrycode <> ''
),
grp as (
  select sectioncode, platenumber, count(*) cnt, min(snapshottime) st, max(snapshottime) et
  from snap group by 1,2 having count(*) >= 3
),
fee as (
  select g.section_code as fsec, split_part(t.vehicleplate, '_', 1) as fplate,
         t.transtime, t.fee, t.axlecount
  from jl_data01.ods_lwzxsfsj_fee_records_01 t
  left join jl_data01.ods_szdn_gantry g on t.gantryid = g.gantry_code
  where t.transtime >= '2026-12-25 00:00:00' and t.transtime <= '2026-12-25 23:59:59'
),
stat as (
  select gr.sectioncode, gr.platenumber, gr.cnt,
    count(fe.transtime) filter (where fe.fee > 0) as free_cnt,
    min(fe.axlecount) as ax_min, max(fe.axlecount) as ax_max
  from grp gr left join fee fe
    on fe.fsec = gr.sectioncode and fe.fplate = gr.platenumber and fe.transtime between gr.st and gr.et
  group by gr.sectioncode, gr.platenumber, gr.cnt
)
select 'free=0' as bucket, count(*)::text from stat where free_cnt = 0
union all select 'axle_drop (free>0 & max>min)', count(*)::text from stat where free_cnt > 0 and ax_max > ax_min
union all select 'partial (miss>=2)', count(*)::text from stat where free_cnt > 0 and (cnt - free_cnt) >= 2
union all select 'neither', count(*)::text from stat where not (free_cnt = 0 or (ax_max is not null and ax_max > ax_min) or (free_cnt > 0 and cnt - free_cnt >= 2));

select sectioncode, platenumber, count(*) cnt, min(snapshottime) st, max(snapshottime) et
from jl_data01.ods_rt_szdn_snapshot_flow_addcode
where snapshottime >= '2026-12-25 00:00:00' and gantrycode <> ''
group by 1,2 order by 3 desc limit 8;

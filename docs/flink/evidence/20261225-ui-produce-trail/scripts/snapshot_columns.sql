\pset pager off
select column_name,data_type,is_nullable,column_default from information_schema.columns where table_schema='jl_data01' and table_name='ods_rt_szdn_snapshot_flow_addcode' order by ordinal_position;
select big_id,datasource,platenumber,platecolor,gantrycode,sectioncode,lon,lat,snapshottime::text,datauuid,cartypecode,platecolorcode,loadtime::text from jl_data01.ods_rt_szdn_snapshot_flow_addcode where platecolor='黄色' and snapshottime>='2026-12-25' and sectioncode is not null and gantrycode is not null limit 1;

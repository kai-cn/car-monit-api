\pset pager off
\echo '== car_info test rows =='
select car_no,status,last_pass_type,last_pass_longitude,last_pass_latitude,left(gantry_code,90) as gantry_code,length(track_josn) as track_len,remark
from carmonit.car_info where remark='20261225实时轨迹联调测试' order by car_no;
\echo '== car_info totals =='
select count(*) total, count(distinct car_no) distinct_plates, count(*) filter (where status='1') online from carmonit.car_info;
\echo '== car_suspicious =='
select count(*) total, count(*) filter (where car_no='赣A9T25T') test_plate_rows from carmonit.car_suspicious;
select car_no,car_type,escaped_type,escaped_type_name,left(in_station,40) in_station,left(out_station,40) out_station,status
from carmonit.car_suspicious where car_no='赣A9T25T';
\echo '== test snapshot rows =='
select big_id,platenumber,platecolor,gantrycode,sectioncode,snapshottime::text from jl_data01.ods_rt_szdn_snapshot_flow_addcode
where big_id like '90000000000000025%' order by big_id;
\echo '== dirty tables still exist (carmonit) =='
select table_name from information_schema.tables where table_schema='carmonit' and table_name like '%dirty%' order by 1;

\pset pager off
\echo '== cleanup 20261225 chain test data (optional) =='
delete from carmonit.car_info where remark = '20261225实时轨迹联调测试';
delete from jl_data01.ods_rt_szdn_snapshot_flow_addcode where big_id like '90000000000000025%';
delete from carmonit.car_suspicious where car_no = '赣A9T25T';
\echo '== remaining test markers =='
select count(*) as test_car_info_rows from carmonit.car_info where remark = '20261225实时轨迹联调测试';
select count(*) as test_snapshot_rows from jl_data01.ods_rt_szdn_snapshot_flow_addcode where big_id like '90000000000000025%';
select count(*) as test_suspicious_rows from carmonit.car_suspicious where car_no = '赣A9T25T';

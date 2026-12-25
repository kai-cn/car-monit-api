\pset pager off
select column_name,is_nullable,column_default from information_schema.columns where table_schema='carmonit' and table_name='car_info' and is_nullable='NO' order by ordinal_position;
select count(*) from carmonit.car_info where status='1';
select car_no,status,last_pass_longitude,last_pass_latitude,last_pass_type,last_pass_time,gantry_code from carmonit.car_info where status='1' limit 10;

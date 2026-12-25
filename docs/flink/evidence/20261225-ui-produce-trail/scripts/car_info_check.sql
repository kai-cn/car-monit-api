\pset pager off
select column_name,data_type from information_schema.columns where table_schema='carmonit' and table_name='car_info' order by ordinal_position;
select car_no,status,last_pass_type,last_pass_longitude,last_pass_latitude,escaped_type,gantry_code from carmonit.car_info where status='1' limit 20;
select count(*) total, count(*) filter (where status='1') online, count(*) filter (where status='0') offline from carmonit.car_info;

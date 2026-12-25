\pset pager off
select car_no,status,last_pass_type,last_pass_longitude,last_pass_latitude,last_pass_time::text,left(gantry_code,80) as gantry_code, length(track_josn) as track_len from carmonit.car_info where car_no in ('浙FFBN8N','粤DGS16V','赣G35C0A');
select count(*) as warning_rows, count(distinct car_no) as cars from carmonit.car_warning_info;
select car_no,count(*) from carmonit.car_warning_info group by 1 order by 2 desc limit 5;

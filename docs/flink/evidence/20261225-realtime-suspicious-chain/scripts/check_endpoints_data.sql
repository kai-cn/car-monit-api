\pset pager off
\echo '== car_warning_info sample and status =='
select count(*) total from carmonit.car_warning_info;
select car_no,gantry_station_id,gantryt_station,road_code,section_code,back_col1,del_flag,gantry_time::text,left(track_josn,200) tj from carmonit.car_warning_info order by create_time desc nulls last limit 8;
\echo '== suspicious rows quality =='
select count(*) total, count(*) filter (where car_no is not null and car_no <> '') with_car, count(*) filter (where car_no is null or car_no = '') empty_car, count(*) filter (where del_flag='0') del0 from carmonit.car_suspicious;
select car_no,car_type,escaped_type,in_station,gantryt_station,del_flag,create_time::text from carmonit.car_suspicious where car_no is not null and car_no<>'' order by create_time desc nulls last limit 5;
\echo '== Redis live points for ZheFFBN8N gantrycapture =='

select count(*) as total,
       count(*) filter (where gantryt_station ~ '^[A-Z]' or out_gantryt_station ~ '^[A-Z]') as raw_code_gantries,
       count(*) filter (where car_type='99' or car_vehicle='99' or car_type is null) as unknown_types,
       count(*) filter (where car_num is null or pass_type is null or pass_type='') as missing_axle_pass,
       count(*) filter (where remark like '泰赣%') as taigan_remarks
from carmonit.car_suspicious
where del_flag='0' and in_time >= '2026-12-01' and in_time <= '2026-12-25 00:00:00';

select gantryt_station || ' -> ' || out_gantryt_station || ' | ' || plate_color || ' ' || car_type || ' ' || car_vehicle || ' ax=' || car_num || ' ' || pass_type || ' ' || escaped_type || ' | ' || left(remark, 45) as sample
from carmonit.car_suspicious
where del_flag='0' and in_time >= '2026-12-01' and in_time <= '2026-12-25 00:00:00'
order by in_time desc limit 5;

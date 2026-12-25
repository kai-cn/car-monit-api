select count(*) as total_today,
  count(*) filter (where car_type='99' or car_type is null) as unknown_car_type,
  count(*) filter (where car_vehicle='99' or car_vehicle is null) as unknown_car_vehicle,
  count(*) filter (where car_num is null) as missing_axle,
  count(*) filter (where pass_type is null or pass_type='') as missing_pass,
  count(*) filter (where gantryt_station ~ '^[A-Z]' or out_gantryt_station ~ '^[A-Z]' or gantryt_station is null or out_gantryt_station is null) as bad_gantry_name,
  count(distinct remark_prefix) as dummy
from (select remark, car_type, car_vehicle, car_num, pass_type, gantryt_station, out_gantryt_station,
      split_part(remark, '路段', 1) as remark_prefix from carmonit.car_suspicious
      where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26') t;

select 'plate_color' k, plate_color v, count(*) c from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' group by plate_color
union all select 'escaped_type', escaped_type, count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' group by escaped_type
union all select 'car_type', car_type, count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' group by car_type
union all select 'car_vehicle', car_vehicle, count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' group by car_vehicle
union all select 'pass_type', pass_type, count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' group by pass_type
order by 1, 3 desc;

select remark from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' group by remark order by count(*) desc limit 15;
select gantryt_station, out_gantryt_station, plate_color, car_type, car_vehicle, car_num, pass_type, escaped_type, remark
from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' order by create_time desc limit 8;

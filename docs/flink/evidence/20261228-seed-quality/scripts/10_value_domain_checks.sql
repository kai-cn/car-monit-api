-- 造数取值域/格式校验（修复后）
\echo '== fee.cid 格式与唯一性 =='
SELECT count(*) AS rows,
       count(cid) AS cid_nonnull,
       count(DISTINCT cid) AS cid_distinct,
       count(*) FILTER (WHERE cid ~ '^[0-9a-f]{32}$') AS cid_32hex,
       count(*) FILTER (WHERE cid !~ '^[0-9a-f]{32}$') AS cid_bad_format
FROM jl_seedcheck.ods_lwzxsfsj_fee_records_01;

\echo '== fee 终端号/入口车道/费率版本 =='
SELECT count(*) FILTER (WHERE terminal_no > 0) AS terminal_no_pos,
       count(*) FILTER (WHERE terminal_trans_no > 0) AS terminal_trans_no_pos,
       count(*) FILTER (WHERE entry_lane_type BETWEEN 1 AND 16) AS lane_type_ok,
       count(*) FILTER (WHERE rate_version IS NOT NULL) AS rate_version_ok,
       min(fee), max(fee), min(trans_fee), max(trans_fee)
FROM jl_seedcheck.ods_lwzxsfsj_fee_records_01;

\echo '== 称重：轴重 blob 与 axle_num 一致、图片 JSON 合法、location 命中字典 =='
SELECT count(*) AS rows,
       count(*) FILTER (WHERE axle_weights_bin IS NOT NULL
                          AND (get_byte(axle_weights_bin, 0)) = axle_num) AS axle_blob_matches,
       count(*) FILTER (WHERE jsonb_typeof(weighing_images) = 'array'
                          AND jsonb_array_length(weighing_images) = 3) AS images_ok,
       count(*) FILTER (WHERE location_id IS NOT NULL) AS location_ok,
       count(*) FILTER (WHERE is_overweight = (over_weight > 0)) AS overweight_consistent,
       count(*) FILTER (WHERE vehicle_weight - over_weight = limit_weight
                          OR (is_overweight = false AND over_weight = 0)) AS weight_consistent
FROM jl_seedcheck.ods_szdn_province_border_vehicle_weight_newstructure;

\echo '== 服务区：service_id 命中 dim_service_area =='
SELECT count(*) AS rows, count(s.service_id) AS service_id_nonnull,
       count(*) FILTER (WHERE d.service_id IS NOT NULL) AS service_id_valid
FROM jl_seedcheck.ods_cxzt_fwqclls s
LEFT JOIN jl_seedcheck.dim_service_area d ON d.service_id = s.service_id;

\echo '== 出入口 ext 关键格式 =='
SELECT count(*) AS enter_ext_rows,
       count(*) FILTER (WHERE card_id ~ '^[0-9A-F]{16}$') AS card_id_16hex,
       count(*) FILTER (WHERE tac ~ '^[0-9A-F]{8}$') AS tac_8hex,
       count(*) FILTER (WHERE electrical_percentage BETWEEN 0 AND 100) AS elec_ok
FROM jl_seedcheck.ods_lwzxsfsj_fee_station_enter_01_ext;
SELECT count(*) AS exit_ext_rows,
       count(*) FILTER (WHERE jsonb_typeof(split_province) = 'array') AS split_ok,
       count(*) FILTER (WHERE tac ~ '^[0-9A-F]{8}$') AS tac_8hex,
       count(*) FILTER (WHERE en_vehicle_class BETWEEN 1 AND 6) AS en_class_ok
FROM jl_seedcheck.ods_lwzxsfsj_fee_station_exit_01_ext;

\echo '== 轨迹点分布与唯一性（修复后）=='
SELECT count(*) AS trail_rows, sum(point_count) AS points,
       count(*) FILTER (WHERE point_count < 2) AS too_few_points,
       count(DISTINCT cid) AS cid_distinct
FROM jl_seedcheck.zdata_trail_fitting;

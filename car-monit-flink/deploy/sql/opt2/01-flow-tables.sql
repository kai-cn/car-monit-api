-- ============================================================================
-- opt2（第十四轮）8 张 ODS 流水表：字段类型/列序/编码优化后的最终 DDL
-- 依据：docs/flink/33-流水表与轨迹表全链路优化v2-25M实测.md
-- 说明：
--   1) 与 25,000,000 行 A/B 基准使用的表定义逐列一致（未分区）；
--      生产仍由 06-cold-hot-partitions.sql 按时间做冷热分区包裹，列定义不变。
--   2) 索引定义见 03-indexes.sql；所有时间/车牌复合索引均为 ASC（倒序查询走
--      Index Scan Backward），避免追加写时 DESC 索引左端页分裂膨胀。
--   3) 从 legacy/opt 迁移按「加列 → 双写 → 回填 → 切读 → 删旧列」五步走，
--      不要对 2 亿行大表原地 ALTER TYPE。
-- ============================================================================
SET search_path TO jl_data01;

-- 门架抓拍（26 列）
CREATE TABLE IF NOT EXISTS "ods_rt_szdn_snapshot_flow_addcode" (
  "big_id" bigint,
  "snapshottime" timestamp(6),
  "receivedtime" timestamp(6),
  "loadtime" timestamp(6),
  "lon" integer,
  "lat" integer,
  "device_ip" integer,
  "siteid" smallint,
  "gantry_id" smallint,
  "road_id" smallint,
  "section_id" smallint,
  "toll_id" smallint,
  "org_id" integer,
  "laneid" smallint,
  "plate_color" smallint,
  "plate_type" smallint,
  "plate_confidence" smallint,
  "car_brand" smallint,
  "car_color" smallint,
  "car_type" smallint,
  "direction" smallint,
  "gradelevel" smallint,
  "datasource" smallint,
  "cameratype" smallint,
  "plate" varchar(16),
  "datauuid" uuid
);
COMMENT ON TABLE "ods_rt_szdn_snapshot_flow_addcode" IS '门架抓拍（opt2 紧凑字段设计；DDL 见 deploy/sql/opt2/01-flow-tables.sql）';

-- 省界抓拍（38 列）
CREATE TABLE IF NOT EXISTS "ods_rt_szdn_snapshot_flow_provcapture_addcode" (
  "big_id" bigint,
  "headcapturetime" timestamp(6),
  "sidecapturetime" timestamp(6),
  "tailcapturetime" timestamp(6),
  "uploadtime" timestamp(6),
  "loadtime" timestamp(6),
  "lon" integer,
  "lat" integer,
  "device_ip" integer,
  "siteid" smallint,
  "gantry_id" smallint,
  "plate_color" smallint,
  "tail_plate_color" smallint,
  "speed" smallint,
  "car_model_code" smallint,
  "car_class" smallint,
  "axle_count" smallint,
  "car_weight" smallint,
  "car_length" smallint,
  "car_height" smallint,
  "wheel_base" smallint,
  "wheel_count" smallint,
  "head_lane" smallint,
  "tail_lane" smallint,
  "side_lane" smallint,
  "head_direction" smallint,
  "side_direction" smallint,
  "datasource" smallint,
  "result_type" smallint,
  "cover" smallint,
  "env_state" smallint,
  "avg_authority" smallint,
  "first_authority" smallint,
  "grade_level" smallint,
  "plate" varchar(16),
  "tail_plate" varchar(16),
  "guid" uuid,
  "datauuid" uuid
);
COMMENT ON TABLE "ods_rt_szdn_snapshot_flow_provcapture_addcode" IS '省界抓拍（opt2 紧凑字段设计；DDL 见 deploy/sql/opt2/01-flow-tables.sql）';

-- 收费站抓拍（22 列）
CREATE TABLE IF NOT EXISTS "ods_rt_szdn_snapshot_flow_stationcapture_addcode" (
  "big_id" bigint,
  "snapshottime" timestamp(6),
  "receivedtime" timestamp(6),
  "loadtime" timestamp(6),
  "toll_id" smallint,
  "org_id" integer,
  "device_ip" integer,
  "siteid" smallint,
  "laneid" smallint,
  "plate_color" smallint,
  "plate_type" smallint,
  "plate_confidence" smallint,
  "car_brand" smallint,
  "car_color" smallint,
  "car_type" smallint,
  "cardirection" smallint,
  "maindirection" smallint,
  "datasource" smallint,
  "cameratype" smallint,
  "gradelevel" smallint,
  "plate" varchar(16),
  "datauuid" uuid
);
COMMENT ON TABLE "ods_rt_szdn_snapshot_flow_stationcapture_addcode" IS '收费站抓拍（opt2 紧凑字段设计；DDL 见 deploy/sql/opt2/01-flow-tables.sql）';

-- 收费流水（34 列）
CREATE TABLE IF NOT EXISTS "ods_lwzxsfsj_fee_records_01" (
  "big_id" bigint,
  "transtime" timestamp(6),
  "entime" timestamp(6),
  "receivetime" timestamp(6),
  "lastgantrytime" timestamp(6),
  "load_time" timestamp(6),
  "gantry_id" smallint,
  "gantry_type" smallint,
  "gantry_order_num" integer,
  "entry_station_id" smallint,
  "entry_lane_id" smallint,
  "plate_color" smallint,
  "media_type" smallint,
  "trade_type" smallint,
  "trans_type" smallint,
  "service_type" smallint,
  "axle_count" smallint,
  "total_weight" integer,
  "obu_id" integer,
  "obu_sn" bytea,
  "obu_mac" bytea,
  "fee" integer,
  "pay_fee" integer,
  "discount_fee" integer,
  "fee_mileage" integer,
  "path_fit_flag" smallint,
  "match_status" smallint,
  "deal_status" smallint,
  "pass_state" smallint,
  "obu_pass_state" smallint,
  "trade_result" smallint,
  "obu_trade_result" smallint,
  "rate_fit_count" smallint,
  "rate_version" smallint,
  "grade_level" smallint,
  "plate" varchar(16),
  "cid" uuid
);
COMMENT ON TABLE "ods_lwzxsfsj_fee_records_01" IS '收费流水（opt2 紧凑字段设计；DDL 见 deploy/sql/opt2/01-flow-tables.sql）';

-- 入口站流水（20 列）
CREATE TABLE IF NOT EXISTS "ods_lwzxsfsj_fee_station_enter_01" (
  "big_id" bigint,
  "entime" timestamp(6),
  "receivetime" timestamp(6),
  "load_time" timestamp(6),
  "entry_station_id" smallint,
  "entry_lane_id" smallint,
  "vehicle_class" smallint,
  "vehicle_type" smallint,
  "axle_count" smallint,
  "en_weight" integer,
  "trans_fee" integer,
  "media_type" smallint,
  "lane_type" smallint,
  "trans_type" smallint,
  "oper_id" integer,
  "shift" smallint,
  "grade_level" smallint,
  "terminal_no" integer,
  "terminal_trans_no" integer,
  "plate" varchar(16),
  "cid" uuid
);
COMMENT ON TABLE "ods_lwzxsfsj_fee_station_enter_01" IS '入口站流水（opt2 紧凑字段设计；DDL 见 deploy/sql/opt2/01-flow-tables.sql）';

-- 出口站流水（32 列）
CREATE TABLE IF NOT EXISTS "ods_lwzxsfsj_fee_station_exit_01" (
  "big_id" bigint,
  "entime" timestamp(6),
  "extime" timestamp(6),
  "receivetime" timestamp(6),
  "load_time" timestamp(6),
  "entry_station_id" smallint,
  "entry_lane_id" smallint,
  "exit_station_id" smallint,
  "exit_lane_id" smallint,
  "vehicle_class" smallint,
  "vehicle_type" smallint,
  "axle_count" smallint,
  "en_weight" integer,
  "ex_weight" integer,
  "fee" integer,
  "pay_fee" integer,
  "trans_fee" integer,
  "discount_fee" integer,
  "fee_mileage" integer,
  "fee_rate" integer,
  "media_type" smallint,
  "lane_type" smallint,
  "trans_type" smallint,
  "trans_pay_type" smallint,
  "oper_id" integer,
  "shift" smallint,
  "grade_level" smallint,
  "province_count" smallint,
  "prov_trans_count" smallint,
  "terminal_no" integer,
  "terminal_trans_no" integer,
  "obu_id" integer,
  "obu_sn" bytea,
  "obu_mac" bytea,
  "plate" varchar(16),
  "cid" uuid
);
COMMENT ON TABLE "ods_lwzxsfsj_fee_station_exit_01" IS '出口站流水（opt2 紧凑字段设计；DDL 见 deploy/sql/opt2/01-flow-tables.sql）';

-- 省界称重（23 列）
CREATE TABLE IF NOT EXISTS "ods_szdn_province_border_vehicle_weight_newstructure" (
  "datauuid" uuid,
  "check_time" timestamp(6),
  "load_time" timestamp(6),
  "site_id" smallint,
  "location_id" smallint,
  "lane_no" smallint,
  "plate_color" smallint,
  "plate_type" smallint,
  "vehicle_color" smallint,
  "vehicle_type" smallint,
  "vehicle_speed" smallint,
  "is_overweight" boolean,
  "axle_num" smallint,
  "over_weight" integer,
  "vehicle_weight" integer,
  "limit_weight" integer,
  "axle_model" smallint,
  "load_rate" smallint,
  "grade_level" smallint,
  "data_source" smallint,
  "data_type" smallint,
  "plate" varchar(16),
  "axle_weights_bin" bytea
);
COMMENT ON TABLE "ods_szdn_province_border_vehicle_weight_newstructure" IS '省界称重（opt2 紧凑字段设计；DDL 见 deploy/sql/opt2/01-flow-tables.sql）';

-- 服务区流水（16 列）
CREATE TABLE IF NOT EXISTS "ods_cxzt_fwqclls" (
  "big_id" bigint,
  "crosstime" timestamp(6),
  "load_time" timestamp(6),
  "vehicle_brand" smallint,
  "roll_vehicle_type" smallint,
  "direction" smallint,
  "plate_type" smallint,
  "danger_mark" smallint,
  "axle_count" smallint,
  "device_id" smallint,
  "ip_address" integer,
  "service_id" smallint,
  "vehicle_type" smallint,
  "grade_level" smallint,
  "plate" varchar(16),
  "datauuid" uuid
);
COMMENT ON TABLE "ods_cxzt_fwqclls" IS '服务区流水（opt2 紧凑字段设计；DDL 见 deploy/sql/opt2/01-flow-tables.sql）';

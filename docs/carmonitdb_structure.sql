/*
 Navicat Premium Data Transfer

 Source Server         : WSL gauss3.0 5432
 Source Server Type    : PostgreSQL
 Source Server Version : 90204 (90204)
 Source Host           : 127.0.0.1:5432
 Source Catalog        : RuoYi
 Source Schema         : carmonitdb

 Target Server Type    : PostgreSQL
 Target Server Version : 90204 (90204)
 File Encoding         : 65001

 Date: 30/11/2026 20:32:55
*/


-- ----------------------------
-- Table structure for base_config_service_area
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."base_config_service_area";
CREATE TABLE "carmonitdb"."base_config_service_area" (
  "fwqbm" varchar(100) COLLATE "pg_catalog"."default",
  "fwqmc" varchar(100) COLLATE "pg_catalog"."default",
  "lon" varchar(100) COLLATE "pg_catalog"."default",
  "lat" varchar(100) COLLATE "pg_catalog"."default",
  "road_code" varchar(100) COLLATE "pg_catalog"."default",
  "section_code" varchar(100) COLLATE "pg_catalog"."default",
  "pile_no" varchar(100) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."base_config_service_area"."fwqbm" IS '判定进入的服务区编码';
COMMENT ON COLUMN "carmonitdb"."base_config_service_area"."fwqmc" IS '判定进入的服务区名称';
COMMENT ON COLUMN "carmonitdb"."base_config_service_area"."lon" IS '经度';
COMMENT ON COLUMN "carmonitdb"."base_config_service_area"."lat" IS '维度';
COMMENT ON COLUMN "carmonitdb"."base_config_service_area"."road_code" IS '路线编码';
COMMENT ON COLUMN "carmonitdb"."base_config_service_area"."section_code" IS '路段编码';
COMMENT ON COLUMN "carmonitdb"."base_config_service_area"."pile_no" IS '桩号';
COMMENT ON TABLE "carmonitdb"."base_config_service_area" IS '服务区';

-- ----------------------------
-- Table structure for buss_test
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."buss_test";
CREATE TABLE "carmonitdb"."buss_test" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "bill_name" varchar(100) COLLATE "pg_catalog"."default",
  "bill_type" varchar(10) COLLATE "pg_catalog"."default",
  "amount" numeric(19,2),
  "dept_id" int8,
  "user_id" int8,
  "apply_time" date,
  "apply_time2" timestamp(6),
  "file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "flow_key" varchar(50) COLLATE "pg_catalog"."default",
  "flow_ruid" varchar(50) COLLATE "pg_catalog"."default",
  "flow_apply_oid" varchar(50) COLLATE "pg_catalog"."default",
  "flow_status" varchar(10) COLLATE "pg_catalog"."default",
  "sh_time" timestamp(6),
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."buss_test"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."buss_test"."bill_name" IS '业务名称';
COMMENT ON COLUMN "carmonitdb"."buss_test"."bill_type" IS '业务名称(字典：1业务2其他)';
COMMENT ON COLUMN "carmonitdb"."buss_test"."amount" IS '金额';
COMMENT ON COLUMN "carmonitdb"."buss_test"."dept_id" IS '部门id';
COMMENT ON COLUMN "carmonitdb"."buss_test"."user_id" IS '人员id';
COMMENT ON COLUMN "carmonitdb"."buss_test"."apply_time" IS '申请时间';
COMMENT ON COLUMN "carmonitdb"."buss_test"."apply_time2" IS '时间时分秒';
COMMENT ON COLUMN "carmonitdb"."buss_test"."file_ids" IS '附件(逗号多个分割)';
COMMENT ON COLUMN "carmonitdb"."buss_test"."flow_key" IS '流程key';
COMMENT ON COLUMN "carmonitdb"."buss_test"."flow_ruid" IS '流程实例ID';
COMMENT ON COLUMN "carmonitdb"."buss_test"."flow_apply_oid" IS '流程申请ID';
COMMENT ON COLUMN "carmonitdb"."buss_test"."flow_status" IS '流程状态(1起草中2审批中3审批通过4退回修改5审批拒绝)';
COMMENT ON COLUMN "carmonitdb"."buss_test"."sh_time" IS '审核时间';
COMMENT ON COLUMN "carmonitdb"."buss_test"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."buss_test"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."buss_test"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."buss_test"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."buss_test"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."buss_test"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."buss_test"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."buss_test"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."buss_test"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."buss_test"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."buss_test"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."buss_test"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."buss_test" IS '业务测试';

-- ----------------------------
-- Table structure for car_aduit_free
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_aduit_free";
CREATE TABLE "carmonitdb"."car_aduit_free" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "confirm_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "org_id" varchar(100) COLLATE "pg_catalog"."default",
  "org_name" varchar(100) COLLATE "pg_catalog"."default",
  "user_ids" text COLLATE "pg_catalog"."default",
  "user_names" text COLLATE "pg_catalog"."default",
  "amount" numeric(19,2),
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."confirm_id" IS '确认补缴id';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."org_id" IS '处理单位id';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."org_name" IS '处理单位';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."user_ids" IS '录入人员ids';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."user_names" IS '处理人员';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."amount" IS '拆分金额';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_aduit_free"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_aduit_free" IS '补缴处理';

-- ----------------------------
-- Table structure for car_confim_free
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_confim_free";
CREATE TABLE "carmonitdb"."car_confim_free" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "link_name" varchar(50) COLLATE "pg_catalog"."default",
  "link_phone" varchar(50) COLLATE "pg_catalog"."default",
  "org_id" varchar(100) COLLATE "pg_catalog"."default",
  "org_name" varchar(100) COLLATE "pg_catalog"."default",
  "user_ids" text COLLATE "pg_catalog"."default",
  "user_names" text COLLATE "pg_catalog"."default",
  "amount" numeric(19,2),
  "aduit_amount" numeric(19,2),
  "except_ids" text COLLATE "pg_catalog"."default" NOT NULL,
  "escaped_types" varchar(200) COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."link_name" IS '司机名称';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."link_phone" IS '联系方式';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."org_id" IS '录入单位id';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."org_name" IS '录入单位';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."user_ids" IS '录入人员ids';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."user_names" IS '录入人员';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."amount" IS '拆分金额';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."aduit_amount" IS '处理金额';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."except_ids" IS '异常流水ids';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."escaped_types" IS '逃费类型s';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_confim_free"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_confim_free" IS '确认补缴';

-- ----------------------------
-- Table structure for car_except_record
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_except_record";
CREATE TABLE "carmonitdb"."car_except_record" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "car_num" int4,
  "pass_type" varchar(100) COLLATE "pg_catalog"."default",
  "in_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "in_station" varchar(100) COLLATE "pg_catalog"."default",
  "in_time" timestamp(6),
  "out_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "out_station" varchar(100) COLLATE "pg_catalog"."default",
  "out_time" timestamp(6),
  "total_amount" numeric(19,2),
  "charge_amount" numeric(19,2),
  "dif_amount" numeric(19,2),
  "escaped_type" varchar(50) COLLATE "pg_catalog"."default",
  "confirm_id" varchar(50) COLLATE "pg_catalog"."default",
  "remark" varchar(1000) COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_except_record"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."car_num" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."pass_type" IS '通行标识（1人工2ETC）';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."in_station_id" IS '入口站id';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."in_station" IS '入口站';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."in_time" IS '入口时间';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."out_station_id" IS '出口站id';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."out_station" IS '出口站';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."out_time" IS '出口时间';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."total_amount" IS '应缴金额';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."charge_amount" IS '收费金额';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."dif_amount" IS '差额';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."escaped_type" IS '逃费类型（字典：1少轴2屏蔽3货车客标4有入无出5绿通换挂）';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."confirm_id" IS '确认补缴id';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."status" IS '状态（0未补交1.部分补缴2全部补交）';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_except_record"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_except_record" IS '异常车辆流水';

-- ----------------------------
-- Table structure for car_fee_record
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_fee_record";
CREATE TABLE "carmonitdb"."car_fee_record" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "in_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "in_station" varchar(100) COLLATE "pg_catalog"."default",
  "in_time" timestamp(6),
  "out_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "out_station" varchar(100) COLLATE "pg_catalog"."default",
  "out_time" timestamp(6),
  "charge_type" varchar(10) COLLATE "pg_catalog"."default",
  "amount" numeric(19,2),
  "except_id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."in_station_id" IS '入口站id';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."in_station" IS '入口站';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."in_time" IS '入口时间';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."out_station_id" IS '出口站id';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."out_station" IS '出口站';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."out_time" IS '出口时间';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."charge_type" IS '交易类型（字典：1出口交易2逃费补缴）';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."amount" IS '收费金额';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."except_id" IS '异常流水id';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_fee_record"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_fee_record" IS '收费流水';

-- ----------------------------
-- Table structure for car_info
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_info";
CREATE TABLE "carmonitdb"."car_info" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "car_num" int4,
  "escaped_type" varchar(50) COLLATE "pg_catalog"."default",
  "escaped_type_name" varchar(200) COLLATE "pg_catalog"."default",
  "escaped_amount" numeric(19,2),
  "escaped_num" int4,
  "return_amount" numeric(19,2),
  "total_amount" numeric(19,2),
  "charge_amount" numeric(19,2),
  "dif_amount" numeric(19,2),
  "auit_org_id" varchar(1000) COLLATE "pg_catalog"."default",
  "auit_org_name" varchar(1000) COLLATE "pg_catalog"."default",
  "is_white" varchar(10) COLLATE "pg_catalog"."default",
  "white_remark" varchar(500) COLLATE "pg_catalog"."default",
  "file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "brand" varchar(100) COLLATE "pg_catalog"."default",
  "plate_color" varchar(10) COLLATE "pg_catalog"."default",
  "plate_type" varchar(100) COLLATE "pg_catalog"."default",
  "car_color" varchar(100) COLLATE "pg_catalog"."default",
  "data_source" varchar(10) COLLATE "pg_catalog"."default",
  "data_source_name" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_time" timestamp(6),
  "last_pass_picture" varchar(500) COLLATE "pg_catalog"."default",
  "last_pass_type" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_address" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_longitude" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_latitude" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_cardirection" varchar(100) COLLATE "pg_catalog"."default",
  "road_section_id" varchar(100) COLLATE "pg_catalog"."default",
  "section_code" varchar(128) COLLATE "pg_catalog"."default",
  "road_section_name" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_time" timestamp(6),
  "next_pass_type" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_address" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_longitude" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_latitude" varchar(100) COLLATE "pg_catalog"."default",
  "track_id" varchar(100) COLLATE "pg_catalog"."default",
  "track_josn" text COLLATE "pg_catalog"."default",
  "org_id" varchar(100) COLLATE "pg_catalog"."default",
  "org_code" varchar(128) COLLATE "pg_catalog"."default",
  "org_name" varchar(100) COLLATE "pg_catalog"."default",
  "gantry_code" text COLLATE "pg_catalog"."default",
  "road_code" varchar(128) COLLATE "pg_catalog"."default",
  "road_name" varchar(128) COLLATE "pg_catalog"."default",
  "toll_code" varchar(128) COLLATE "pg_catalog"."default",
  "toll_name" varchar(128) COLLATE "pg_catalog"."default",
  "link_name" varchar(50) COLLATE "pg_catalog"."default",
  "link_phone" varchar(50) COLLATE "pg_catalog"."default",
  "fwqbm" varchar(255) COLLATE "pg_catalog"."default",
  "fwqmc" varchar(255) COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_info"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_info"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_info"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_info"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_info"."car_num" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."car_info"."escaped_type" IS '逃费类型（字典：1少轴2屏蔽3货车客标4有入无出5绿通换挂）';
COMMENT ON COLUMN "carmonitdb"."car_info"."escaped_type_name" IS '逃费类型名称';
COMMENT ON COLUMN "carmonitdb"."car_info"."escaped_amount" IS '逃费金额（元）';
COMMENT ON COLUMN "carmonitdb"."car_info"."escaped_num" IS '逃费次数(反改)';
COMMENT ON COLUMN "carmonitdb"."car_info"."return_amount" IS '累计追缴金额（元）';
COMMENT ON COLUMN "carmonitdb"."car_info"."total_amount" IS '应缴金额';
COMMENT ON COLUMN "carmonitdb"."car_info"."charge_amount" IS '收费金额';
COMMENT ON COLUMN "carmonitdb"."car_info"."dif_amount" IS '差额';
COMMENT ON COLUMN "carmonitdb"."car_info"."auit_org_id" IS '处理单位id';
COMMENT ON COLUMN "carmonitdb"."car_info"."auit_org_name" IS '处理单位';
COMMENT ON COLUMN "carmonitdb"."car_info"."is_white" IS '是否在白名单（0否1是）';
COMMENT ON COLUMN "carmonitdb"."car_info"."white_remark" IS '白名单原因';
COMMENT ON COLUMN "carmonitdb"."car_info"."file_ids" IS '图片(附件ids)';
COMMENT ON COLUMN "carmonitdb"."car_info"."brand" IS '车辆品牌';
COMMENT ON COLUMN "carmonitdb"."car_info"."plate_color" IS '车牌颜色（字典：1白色2黑色）';
COMMENT ON COLUMN "carmonitdb"."car_info"."plate_type" IS '车牌类型';
COMMENT ON COLUMN "carmonitdb"."car_info"."car_color" IS '车辆颜色（字典：1白色2黑色）';
COMMENT ON COLUMN "carmonitdb"."car_info"."data_source" IS '数据来源(1?架抓拍2收费站抓拍)3服务区抓拍)4省界抓拍)';
COMMENT ON COLUMN "carmonitdb"."car_info"."data_source_name" IS '来源名称';
COMMENT ON COLUMN "carmonitdb"."car_info"."last_pass_time" IS '最后通行时间';
COMMENT ON COLUMN "carmonitdb"."car_info"."last_pass_picture" IS '最后通行图片';
COMMENT ON COLUMN "carmonitdb"."car_info"."last_pass_type" IS '最后通行类型(1?架2收费拍)3服务区)';
COMMENT ON COLUMN "carmonitdb"."car_info"."last_pass_address" IS '最后通行地址';
COMMENT ON COLUMN "carmonitdb"."car_info"."last_pass_longitude" IS '最后通行经度';
COMMENT ON COLUMN "carmonitdb"."car_info"."last_pass_latitude" IS '最后通行维度';
COMMENT ON COLUMN "carmonitdb"."car_info"."last_pass_cardirection" IS '驾驶(1上行2下行3未知)';
COMMENT ON COLUMN "carmonitdb"."car_info"."road_section_id" IS '管理中心路段id';
COMMENT ON COLUMN "carmonitdb"."car_info"."section_code" IS '所属路段编码';
COMMENT ON COLUMN "carmonitdb"."car_info"."road_section_name" IS '管理中心路段名称';
COMMENT ON COLUMN "carmonitdb"."car_info"."next_pass_time" IS '预计下一个通行时间';
COMMENT ON COLUMN "carmonitdb"."car_info"."next_pass_type" IS '预计下一个通行类型';
COMMENT ON COLUMN "carmonitdb"."car_info"."next_pass_address" IS '预计下一个通行地址';
COMMENT ON COLUMN "carmonitdb"."car_info"."next_pass_longitude" IS '预计下一个通行经度';
COMMENT ON COLUMN "carmonitdb"."car_info"."next_pass_latitude" IS '预计下一个通行维度';
COMMENT ON COLUMN "carmonitdb"."car_info"."track_id" IS '行驶轨迹id';
COMMENT ON COLUMN "carmonitdb"."car_info"."track_josn" IS '行驶轨迹josn';
COMMENT ON COLUMN "carmonitdb"."car_info"."org_id" IS '管理中心id';
COMMENT ON COLUMN "carmonitdb"."car_info"."org_code" IS '所属管理中心机构编码';
COMMENT ON COLUMN "carmonitdb"."car_info"."org_name" IS '管理中心名称';
COMMENT ON COLUMN "carmonitdb"."car_info"."gantry_code" IS '门架编号（分离）';
COMMENT ON COLUMN "carmonitdb"."car_info"."road_code" IS '所属路线编码';
COMMENT ON COLUMN "carmonitdb"."car_info"."road_name" IS '所属路线名称';
COMMENT ON COLUMN "carmonitdb"."car_info"."toll_code" IS '所属收费站编码';
COMMENT ON COLUMN "carmonitdb"."car_info"."toll_name" IS '所属收费站名称';
COMMENT ON COLUMN "carmonitdb"."car_info"."link_name" IS '司机名称';
COMMENT ON COLUMN "carmonitdb"."car_info"."link_phone" IS '联系方式';
COMMENT ON COLUMN "carmonitdb"."car_info"."fwqbm" IS '服务区编码';
COMMENT ON COLUMN "carmonitdb"."car_info"."fwqmc" IS '服务区名称';
COMMENT ON COLUMN "carmonitdb"."car_info"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_info"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_info"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_info"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_info"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_info"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_info"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_info"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_info"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_info"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_info"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_info"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_info" IS '车辆信息';

-- ----------------------------
-- Table structure for car_query_log
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_query_log";
CREATE TABLE "carmonitdb"."car_query_log" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "user_id" varchar(100) COLLATE "pg_catalog"."default",
  "user_name" varchar(100) COLLATE "pg_catalog"."default",
  "user_ip" varchar(100) COLLATE "pg_catalog"."default",
  "model_type" varchar(10) COLLATE "pg_catalog"."default",
  "menu_point" varchar(10) COLLATE "pg_catalog"."default",
  "query_condition" text COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_query_log"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."user_id" IS '用户ID';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."user_name" IS '用户名称';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."user_ip" IS '用户IP';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."model_type" IS '模块菜单(1轨迹单2门架拍识3门架交易流水)';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."menu_point" IS '模块功能(1查看2导出)';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."query_condition" IS '查询条件';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_query_log"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_query_log" IS '车辆查询日志';

-- ----------------------------
-- Table structure for car_route_detail
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_route_detail";
CREATE TABLE "carmonitdb"."car_route_detail" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "route_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "data_source" varchar(10) COLLATE "pg_catalog"."default",
  "data_source_name" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_time" timestamp(6),
  "last_pass_picture" varchar(500) COLLATE "pg_catalog"."default",
  "last_pass_type" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_address" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_longitude" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_latitude" varchar(100) COLLATE "pg_catalog"."default",
  "last_pass_cardirection" varchar(100) COLLATE "pg_catalog"."default",
  "road_section_id" varchar(100) COLLATE "pg_catalog"."default",
  "road_section_name" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_time" timestamp(6),
  "next_pass_type" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_address" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_longitude" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_latitude" varchar(100) COLLATE "pg_catalog"."default",
  "org_id" varchar(100) COLLATE "pg_catalog"."default",
  "org_name" varchar(100) COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."route_id" IS '路线d';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."data_source" IS '数据来源(1?架抓拍2收费站抓拍)3服务区抓拍)4省界抓拍)';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."data_source_name" IS '来源名称';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."last_pass_time" IS '最后通行时间';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."last_pass_picture" IS '最后通行图片';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."last_pass_type" IS '最后通行类型(1?架2收费拍)3服务区)';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."last_pass_address" IS '最后通行地址';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."last_pass_longitude" IS '最后通行经度';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."last_pass_latitude" IS '最后通行维度';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."last_pass_cardirection" IS '驾驶(1上行2下行3未知)';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."road_section_id" IS '管理中心路段id';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."road_section_name" IS '管理中心路段名称';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."next_pass_time" IS '预计下一个通行时间';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."next_pass_type" IS '预计下一个通行类型';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."next_pass_address" IS '预计下一个通行地址';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."next_pass_longitude" IS '预计下一个通行经度';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."next_pass_latitude" IS '预计下一个通行维度';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."org_id" IS '管理中心id';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."org_name" IS '管理中心名称';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_route_detail"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_route_detail" IS '常用路线明细';

-- ----------------------------
-- Table structure for car_route_info
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_route_info";
CREATE TABLE "carmonitdb"."car_route_info" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "car_num" int4,
  "start_address" varchar(100) COLLATE "pg_catalog"."default",
  "start_longitude" varchar(100) COLLATE "pg_catalog"."default",
  "start_latitude" varchar(100) COLLATE "pg_catalog"."default",
  "end_address" varchar(100) COLLATE "pg_catalog"."default",
  "end_longitude" varchar(100) COLLATE "pg_catalog"."default",
  "end_latitude" varchar(100) COLLATE "pg_catalog"."default",
  "route_detail" text COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_route_info"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."car_num" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."start_address" IS '起点通行地址';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."start_longitude" IS '最后通行经度';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."start_latitude" IS '起点通行维度';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."end_address" IS '终点通行地址';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."end_longitude" IS '终点通行经度';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."end_latitude" IS '终点通行维度';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."route_detail" IS '路线明细JOSN';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_route_info"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_route_info" IS '常用路线';

-- ----------------------------
-- Table structure for car_split_record
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_split_record";
CREATE TABLE "carmonitdb"."car_split_record" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "pass_type" varchar(100) COLLATE "pg_catalog"."default",
  "in_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "in_station" varchar(100) COLLATE "pg_catalog"."default",
  "in_time" timestamp(6),
  "out_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "out_station" varchar(100) COLLATE "pg_catalog"."default",
  "out_time" timestamp(6),
  "amount" numeric(19,2),
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_split_record"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."pass_type" IS '通信标识（1人工2ETC）';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."in_station_id" IS '入口站id';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."in_station" IS '入口站';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."in_time" IS '入口时间';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."out_station_id" IS '出口站id';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."out_station" IS '出口站';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."out_time" IS '出口时间';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."amount" IS '拆分金额';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_split_record"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_split_record" IS '拆分流水';

-- ----------------------------
-- Table structure for car_suspicious
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_suspicious";
CREATE TABLE "carmonitdb"."car_suspicious" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "plate_color" varchar(10) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "car_num" int4,
  "pass_type" varchar(100) COLLATE "pg_catalog"."default",
  "in_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "in_station" varchar(100) COLLATE "pg_catalog"."default",
  "in_time" timestamp(6),
  "out_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "out_station" varchar(100) COLLATE "pg_catalog"."default",
  "out_time" timestamp(6),
  "gantry_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "gantryt_station" varchar(100) COLLATE "pg_catalog"."default",
  "gantry_time" timestamp(6),
  "file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "out_gantry_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "out_gantryt_station" varchar(100) COLLATE "pg_catalog"."default",
  "out_gantry_time" timestamp(6),
  "out_file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "escaped_type" varchar(50) COLLATE "pg_catalog"."default",
  "escaped_type_name" varchar(200) COLLATE "pg_catalog"."default",
  "escaped_num" int4,
  "is_except" char(1) COLLATE "pg_catalog"."default",
  "except_remark" varchar(500) COLLATE "pg_catalog"."default",
  "except_file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "check_status" varchar(10) COLLATE "pg_catalog"."default",
  "org_id" varchar(100) COLLATE "pg_catalog"."default",
  "org_name" varchar(100) COLLATE "pg_catalog"."default",
  "is_white" varchar(10) COLLATE "pg_catalog"."default",
  "white_remark" varchar(500) COLLATE "pg_catalog"."default",
  "white_file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "road_code" varchar(128) COLLATE "pg_catalog"."default",
  "road_name" varchar(128) COLLATE "pg_catalog"."default",
  "section_code" varchar(128) COLLATE "pg_catalog"."default",
  "section_name" varchar(128) COLLATE "pg_catalog"."default",
  "track_id" varchar(100) COLLATE "pg_catalog"."default",
  "track_josn" text COLLATE "pg_catalog"."default",
  "track_names" text COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."plate_color" IS '车牌颜色（字典：1白色2黑色）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."car_num" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."pass_type" IS '通行标识（1人工2ETC）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."in_station_id" IS '入口站id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."in_station" IS '入口站';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."in_time" IS '通行时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."out_station_id" IS '出口站id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."out_station" IS '出口站';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."out_time" IS '出口时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."gantry_station_id" IS '门架id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."gantryt_station" IS '门架名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."gantry_time" IS '经过时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."file_ids" IS '图片(附件ids)';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."out_gantry_station_id" IS '终止门架id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."out_gantryt_station" IS '终止门架名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."out_gantry_time" IS '终止经过时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."out_file_ids" IS '终止图片(附件ids)';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."escaped_type" IS '逃费类型（字典：1少轴2屏蔽3货车客标4有入无出5绿通换挂）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."escaped_type_name" IS '逃费类型名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."escaped_num" IS '异常通行门架次数';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."is_except" IS '是否为可疑车辆';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."except_remark" IS '可疑原因';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."except_file_ids" IS '可疑材料';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."check_status" IS '核实状态（0未核实1已核实）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."org_id" IS '管理中心id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."org_name" IS '管理中心名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."is_white" IS '是否在白名单（0否1是）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."white_remark" IS '白名单原因';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."white_file_ids" IS '白名单材料';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."road_code" IS '所属路线编码';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."road_name" IS '所属路线名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."section_code" IS '所属路段编码';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."section_name" IS '所属路段名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."track_id" IS '行驶轨迹id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."track_josn" IS '行驶轨迹josn';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."track_names" IS '轨迹点集合';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_suspicious" IS '可疑车辆';

-- ----------------------------
-- Table structure for car_suspicious_back
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_suspicious_back";
CREATE TABLE "carmonitdb"."car_suspicious_back" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "plate_color" varchar(10) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "car_num" int4,
  "pass_type" varchar(100) COLLATE "pg_catalog"."default",
  "in_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "in_station" varchar(100) COLLATE "pg_catalog"."default",
  "in_time" timestamp(6),
  "out_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "out_station" varchar(100) COLLATE "pg_catalog"."default",
  "out_time" timestamp(6),
  "gantry_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "gantryt_station" varchar(100) COLLATE "pg_catalog"."default",
  "gantry_time" timestamp(6),
  "file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "out_gantry_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "out_gantryt_station" varchar(100) COLLATE "pg_catalog"."default",
  "out_gantry_time" timestamp(6),
  "out_file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "escaped_type" varchar(50) COLLATE "pg_catalog"."default",
  "escaped_type_name" varchar(200) COLLATE "pg_catalog"."default",
  "escaped_num" int4,
  "is_except" char(1) COLLATE "pg_catalog"."default",
  "except_remark" varchar(500) COLLATE "pg_catalog"."default",
  "except_file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "check_status" varchar(10) COLLATE "pg_catalog"."default",
  "org_id" varchar(100) COLLATE "pg_catalog"."default",
  "org_name" varchar(100) COLLATE "pg_catalog"."default",
  "is_white" varchar(10) COLLATE "pg_catalog"."default",
  "white_remark" varchar(500) COLLATE "pg_catalog"."default",
  "white_file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "road_code" varchar(128) COLLATE "pg_catalog"."default",
  "road_name" varchar(128) COLLATE "pg_catalog"."default",
  "section_code" varchar(128) COLLATE "pg_catalog"."default",
  "section_name" varchar(128) COLLATE "pg_catalog"."default",
  "track_id" varchar(100) COLLATE "pg_catalog"."default",
  "track_josn" text COLLATE "pg_catalog"."default",
  "track_names" text COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."plate_color" IS '车牌颜色（字典：1白色2黑色）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."car_num" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."pass_type" IS '通行标识（1人工2ETC）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."in_station_id" IS '入口站id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."in_station" IS '入口站';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."in_time" IS '通行时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."out_station_id" IS '出口站id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."out_station" IS '出口站';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."out_time" IS '出口时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."gantry_station_id" IS '门架id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."gantryt_station" IS '门架名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."gantry_time" IS '经过时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."file_ids" IS '图片(附件ids)';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."out_gantry_station_id" IS '终止门架id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."out_gantryt_station" IS '终止门架名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."out_gantry_time" IS '终止经过时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."out_file_ids" IS '终止图片(附件ids)';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."escaped_type" IS '逃费类型（字典：1少轴2屏蔽3货车客标4有入无出5绿通换挂）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."escaped_type_name" IS '逃费类型名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."escaped_num" IS '异常通行门架次数';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."is_except" IS '是否为可疑车辆';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."except_remark" IS '可疑原因';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."except_file_ids" IS '可疑材料';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."check_status" IS '核实状态（0未核实1已核实）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."org_id" IS '管理中心id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."org_name" IS '管理中心名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."is_white" IS '是否在白名单（0否1是）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."white_remark" IS '白名单原因';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."white_file_ids" IS '白名单材料';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."road_code" IS '所属路线编码';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."road_name" IS '所属路线名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."section_code" IS '所属路段编码';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."section_name" IS '所属路段名称';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."track_id" IS '行驶轨迹id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."track_josn" IS '行驶轨迹josn';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."track_names" IS '轨迹点集合';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_back"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_suspicious_back" IS '可疑车辆';

-- ----------------------------
-- Table structure for car_suspicious_check
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_suspicious_check";
CREATE TABLE "carmonitdb"."car_suspicious_check" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "suspicous_flag" char(1) COLLATE "pg_catalog"."default",
  "escaped_type" varchar(50) COLLATE "pg_catalog"."default",
  "charge_amount" numeric(19,2),
  "total_amount" numeric(19,2),
  "dif_amount" numeric(19,2),
  "attachments" text COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."suspicous_flag" IS '是否为可疑车辆';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."escaped_type" IS '逃费类型（字典：1少轴2屏蔽3货车客标4有入无出5绿通换挂）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."charge_amount" IS '收费金额';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."total_amount" IS '应缴金额';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."dif_amount" IS '差额';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."attachments" IS '附件';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_suspicious_check"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_suspicious_check" IS '可疑车辆人工核实';

-- ----------------------------
-- Table structure for car_track_info
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_track_info";
CREATE TABLE "carmonitdb"."car_track_info" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "longitude" varchar(100) COLLATE "pg_catalog"."default",
  "latitude" varchar(100) COLLATE "pg_catalog"."default",
  "device_type" varchar(100) COLLATE "pg_catalog"."default",
  "device_no" varchar(100) COLLATE "pg_catalog"."default",
  "lane_no" varchar(100) COLLATE "pg_catalog"."default",
  "snap_time" timestamp(6),
  "receive_time" timestamp(6),
  "snap_pic" text COLLATE "pg_catalog"."default",
  "road_section_id" varchar(100) COLLATE "pg_catalog"."default",
  "road_section_name" varchar(100) COLLATE "pg_catalog"."default",
  "track_id" varchar(100) COLLATE "pg_catalog"."default",
  "track_josn" text COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_track_info"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."longitude" IS '经度';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."latitude" IS '维度';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."device_type" IS '设备类型';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."device_no" IS '设备编号';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."lane_no" IS '车道编号';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."snap_time" IS '抓拍时间';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."receive_time" IS '接收时间';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."snap_pic" IS '抓拍图片';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."road_section_id" IS '管理中心路段id';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."road_section_name" IS '管理中心路段名称';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."track_id" IS '行驶轨迹id';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."track_josn" IS '行驶轨迹josn';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_track_info"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_track_info" IS '车辆行驶轨迹';

-- ----------------------------
-- Table structure for car_warning_config
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_warning_config";
CREATE TABLE "carmonitdb"."car_warning_config" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "gantry_code_in" varchar(50) COLLATE "pg_catalog"."default",
  "gantry_name_in" varchar(50) COLLATE "pg_catalog"."default",
  "gantry_code_out" varchar(50) COLLATE "pg_catalog"."default",
  "gantry_name_out" varchar(50) COLLATE "pg_catalog"."default",
  "time_span" int4,
  "fwqbm" varchar(100) COLLATE "pg_catalog"."default",
  "fwqmc" varchar(100) COLLATE "pg_catalog"."default",
  "lon" varchar(100) COLLATE "pg_catalog"."default",
  "lat" varchar(100) COLLATE "pg_catalog"."default",
  "road_code" varchar(100) COLLATE "pg_catalog"."default",
  "section_code" varchar(100) COLLATE "pg_catalog"."default",
  "pile_no" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."gantry_code_in" IS '进入门架编号（分离）';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."gantry_name_in" IS '进入门架名称';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."gantry_code_out" IS '出去门架编号（分离）';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."gantry_name_out" IS '出去门架名称';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."time_span" IS '判定时间间隔（分钟）';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."fwqbm" IS '判定进入的服务区编码';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."fwqmc" IS '判定进入的服务区名称';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."lon" IS '经度';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."lat" IS '维度';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."road_code" IS '路线编码';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."section_code" IS '路段编码';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."pile_no" IS '桩号';
COMMENT ON COLUMN "carmonitdb"."car_warning_config"."remark" IS '备注';
COMMENT ON TABLE "carmonitdb"."car_warning_config" IS '服务区判定规则';

-- ----------------------------
-- Table structure for car_warning_info
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_warning_info";
CREATE TABLE "carmonitdb"."car_warning_info" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_id" varchar(50) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "car_num" int4,
  "in_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "in_station" varchar(100) COLLATE "pg_catalog"."default",
  "in_time" timestamp(6),
  "gantry_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "gantryt_station" varchar(100) COLLATE "pg_catalog"."default",
  "gantry_time" timestamp(6),
  "file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "next_pass_time" timestamp(6),
  "next_pass_type" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_address" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_longitude" varchar(100) COLLATE "pg_catalog"."default",
  "next_pass_latitude" varchar(100) COLLATE "pg_catalog"."default",
  "road_code" varchar(128) COLLATE "pg_catalog"."default",
  "road_name" varchar(128) COLLATE "pg_catalog"."default",
  "section_code" varchar(128) COLLATE "pg_catalog"."default",
  "section_name" varchar(128) COLLATE "pg_catalog"."default",
  "track_id" varchar(100) COLLATE "pg_catalog"."default",
  "track_josn" text COLLATE "pg_catalog"."default",
  "track_names" text COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."car_id" IS '车辆id';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."car_num" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."in_station_id" IS '入口站id';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."in_station" IS '入口站';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."in_time" IS '入口时间';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."gantry_station_id" IS '门架id';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."gantryt_station" IS '门架名称';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."gantry_time" IS '经过时间';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."file_ids" IS '图片(附件ids)';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."next_pass_time" IS '预计下一个通行时间';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."next_pass_type" IS '预计下一个通行类型';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."next_pass_address" IS '预计下一个通行地址';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."next_pass_longitude" IS '预计下一个通行经度';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."next_pass_latitude" IS '预计下一个通行维度';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."road_code" IS '所属路线编码';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."road_name" IS '所属路线名称';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."section_code" IS '所属路段编码';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."section_name" IS '所属路段名称';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."track_id" IS '行驶轨迹id';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."track_josn" IS '行驶轨迹josn';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."track_names" IS '轨迹点集合';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_warning_info"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_warning_info" IS '预警车辆';

-- ----------------------------
-- Table structure for car_warning_rule
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_warning_rule";
CREATE TABLE "carmonitdb"."car_warning_rule" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "rule_name" varchar(100) COLLATE "pg_catalog"."default",
  "notice_range_id" text COLLATE "pg_catalog"."default",
  "notice_range_anme" text COLLATE "pg_catalog"."default",
  "notice" varchar(500) COLLATE "pg_catalog"."default",
  "notice_type" varchar(10) COLLATE "pg_catalog"."default",
  "notice_user_id" text COLLATE "pg_catalog"."default",
  "notice_user_name" text COLLATE "pg_catalog"."default",
  "org_id" text COLLATE "pg_catalog"."default",
  "org_name" text COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."rule_name" IS '规则名称';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."notice_range_id" IS '预警范围id(包含的路段范围)';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."notice_range_anme" IS '预警范围(包含的路段范围)';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."notice" IS '通知';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."notice_type" IS '通知方式';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."notice_user_id" IS '通知人员id';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."notice_user_name" IS '通知人员';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."org_id" IS '所属站/所';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."org_name" IS '所属站/所';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_warning_rule"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_warning_rule" IS '预警规则';

-- ----------------------------
-- Table structure for car_white_info
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."car_white_info";
CREATE TABLE "carmonitdb"."car_white_info" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "plate_color" varchar(10) COLLATE "pg_catalog"."default",
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "car_num" int4,
  "file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."car_white_info"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."plate_color" IS '车牌颜色（字典：1白色2黑色）';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."car_num" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."file_ids" IS '相关附件(附件ids)';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."car_white_info"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."car_white_info" IS '车俩白名单';

-- ----------------------------
-- Table structure for dwd_lczt_fwqjcxx
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."dwd_lczt_fwqjcxx";
CREATE TABLE "carmonitdb"."dwd_lczt_fwqjcxx" (
  "agent_pk" varchar(255) COLLATE "pg_catalog"."default",
  "yxtzj" varchar(255) COLLATE "pg_catalog"."default",
  "fwqbm" varchar(255) COLLATE "pg_catalog"."default",
  "fwqmc" varchar(255) COLLATE "pg_catalog"."default",
  "fxdm" varchar(255) COLLATE "pg_catalog"."default",
  "fxmc" varchar(255) COLLATE "pg_catalog"."default",
  "jd" varchar(255) COLLATE "pg_catalog"."default",
  "wd" varchar(255) COLLATE "pg_catalog"."default",
  "sslxbh" varchar(255) COLLATE "pg_catalog"."default",
  "sslxmc" varchar(255) COLLATE "pg_catalog"."default",
  "ssldbh" varchar(255) COLLATE "pg_catalog"."default",
  "ssldmc" varchar(255) COLLATE "pg_catalog"."default",
  "sczhkgs" varchar(255) COLLATE "pg_catalog"."default",
  "sczhszgs" varchar(255) COLLATE "pg_catalog"."default",
  "mj" varchar(255) COLLATE "pg_catalog"."default",
  "synx" varchar(255) COLLATE "pg_catalog"."default",
  "xzqhdm" varchar(255) COLLATE "pg_catalog"."default",
  "xzqhmc" varchar(255) COLLATE "pg_catalog"."default",
  "ssglzxbm" varchar(255) COLLATE "pg_catalog"."default",
  "ssglzxmc" varchar(255) COLLATE "pg_catalog"."default",
  "yyrq" varchar(255) COLLATE "pg_catalog"."default",
  "cws" varchar(255) COLLATE "pg_catalog"."default",
  "sfszlkk" varchar(255) COLLATE "pg_catalog"."default",
  "cdzs" varchar(255) COLLATE "pg_catalog"."default",
  "sfcyfw" varchar(255) COLLATE "pg_catalog"."default",
  "sftgzsfw" varchar(255) COLLATE "pg_catalog"."default",
  "sftgqxfw" varchar(255) COLLATE "pg_catalog"."default",
  "sftgcsfw" varchar(255) COLLATE "pg_catalog"."default",
  "sftgjyfw" varchar(255) COLLATE "pg_catalog"."default",
  "sftgcshfw" varchar(255) COLLATE "pg_catalog"."default",
  "lyxt" varchar(255) COLLATE "pg_catalog"."default",
  "load_time" varchar(255) COLLATE "pg_catalog"."default",
  "all_col_pk" varchar(255) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."agent_pk" IS '代理主键';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."yxtzj" IS '源系统主键';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."fwqbm" IS '服务区编码';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."fwqmc" IS '服务区名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."fxdm" IS '方向代码';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."fxmc" IS '方向名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."jd" IS '经度';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."wd" IS '纬度';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sslxbh" IS '所属路线编号';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sslxmc" IS '所属路线名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."ssldbh" IS '所属路段编号';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."ssldmc" IS '所属路段名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sczhkgs" IS '所处桩号(K格式)';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sczhszgs" IS '所处桩号(数值格式)';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."mj" IS '面积(平方米)';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."synx" IS '使用年限';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."xzqhdm" IS '行政区划代码';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."xzqhmc" IS '行政区划名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."ssglzxbm" IS '所属管理中心编码';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."ssglzxmc" IS '所属管理中心名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."yyrq" IS '营业日期';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."cws" IS '车位数';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sfszlkk" IS '是否设置了卡口';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."cdzs" IS '充电桩数';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sfcyfw" IS '是否餐饮服务';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sftgzsfw" IS '是否提供住宿服务';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sftgqxfw" IS '是否提供汽修服务';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sftgcsfw" IS '是否提供超市服务';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sftgjyfw" IS '是否提供加油服务';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."sftgcshfw" IS '是否提供厕所服务';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."lyxt" IS '来源系统';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."load_time" IS '加载日期';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_fwqjcxx"."all_col_pk" IS '全字段MD5';
COMMENT ON TABLE "carmonitdb"."dwd_lczt_fwqjcxx" IS '服务区基础信息';

-- ----------------------------
-- Table structure for dwd_lczt_sfsjcxx
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."dwd_lczt_sfsjcxx";
CREATE TABLE "carmonitdb"."dwd_lczt_sfsjcxx" (
  "agent_pk" varchar(255) COLLATE "pg_catalog"."default",
  "yxtzj" varchar(255) COLLATE "pg_catalog"."default",
  "sfsbm" varchar(255) COLLATE "pg_catalog"."default",
  "sfsmc" varchar(255) COLLATE "pg_catalog"."default",
  "jd" varchar(255) COLLATE "pg_catalog"."default",
  "wd" varchar(255) COLLATE "pg_catalog"."default",
  "sslxbh" varchar(255) COLLATE "pg_catalog"."default",
  "sslxmc" varchar(255) COLLATE "pg_catalog"."default",
  "ssldbh" varchar(255) COLLATE "pg_catalog"."default",
  "ssldmc" varchar(255) COLLATE "pg_catalog"."default",
  "sczh_k" varchar(255) COLLATE "pg_catalog"."default",
  "sczh_n" varchar(255) COLLATE "pg_catalog"."default",
  "ssglzxbm" varchar(255) COLLATE "pg_catalog"."default",
  "ssglzxmc" varchar(255) COLLATE "pg_catalog"."default",
  "lyxt" varchar(255) COLLATE "pg_catalog"."default",
  "load_time" varchar(255) COLLATE "pg_catalog"."default",
  "all_col_pk" varchar(255) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."agent_pk" IS '代理主键';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."yxtzj" IS '源系统主键';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."sfsbm" IS '收费所编码';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."sfsmc" IS '收费所名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."jd" IS '经度';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."wd" IS '纬度';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."sslxbh" IS '所属路线编号';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."sslxmc" IS '所属路线名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."ssldbh" IS '所属路段编号';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."ssldmc" IS '所属路段名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."sczh_k" IS '所处桩号(K格式)';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."sczh_n" IS '所处桩号(数值格式)';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."ssglzxbm" IS '所属管理中心编码';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."ssglzxmc" IS '所属管理中心名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."lyxt" IS '来源系统';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."load_time" IS '加载日期';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfsjcxx"."all_col_pk" IS '全字段MD5';
COMMENT ON TABLE "carmonitdb"."dwd_lczt_sfsjcxx" IS '收费所基础信息';

-- ----------------------------
-- Table structure for dwd_lczt_sfzjcxx
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."dwd_lczt_sfzjcxx";
CREATE TABLE "carmonitdb"."dwd_lczt_sfzjcxx" (
  "agent_pk" varchar(255) COLLATE "pg_catalog"."default",
  "yxtzj" varchar(255) COLLATE "pg_catalog"."default",
  "sfzdm" varchar(255) COLLATE "pg_catalog"."default",
  "sfzmc" varchar(255) COLLATE "pg_catalog"."default",
  "jd" varchar(255) COLLATE "pg_catalog"."default",
  "wd" varchar(255) COLLATE "pg_catalog"."default",
  "sslxbh" varchar(255) COLLATE "pg_catalog"."default",
  "sslxmc" varchar(255) COLLATE "pg_catalog"."default",
  "ssldbh" varchar(255) COLLATE "pg_catalog"."default",
  "ssldmc" varchar(255) COLLATE "pg_catalog"."default",
  "sczh_k" varchar(255) COLLATE "pg_catalog"."default",
  "sczh_n" varchar(255) COLLATE "pg_catalog"."default",
  "ssglzxbm" varchar(255) COLLATE "pg_catalog"."default",
  "ssglzxmc" varchar(255) COLLATE "pg_catalog"."default",
  "lyxt" varchar(255) COLLATE "pg_catalog"."default",
  "load_time" varchar(255) COLLATE "pg_catalog"."default",
  "all_col_pk" varchar(255) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."agent_pk" IS '代理主键';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."yxtzj" IS '源系统主键';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."sfzdm" IS '收费站代码';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."sfzmc" IS '收费站名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."jd" IS '经度';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."wd" IS '纬度';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."sslxbh" IS '所属路线编号';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."sslxmc" IS '所属路线名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."ssldbh" IS '所属路段编号';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."ssldmc" IS '所属路段名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."sczh_k" IS '所处桩号(K格式)';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."sczh_n" IS '所处桩号(数值格式)';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."ssglzxbm" IS '所属管理中心编码';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."ssglzxmc" IS '所属管理中心名称';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."lyxt" IS '来源系统';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."load_time" IS '加载日期';
COMMENT ON COLUMN "carmonitdb"."dwd_lczt_sfzjcxx"."all_col_pk" IS '全字段MD5';
COMMENT ON TABLE "carmonitdb"."dwd_lczt_sfzjcxx" IS '收费站基础信息';

-- ----------------------------
-- Table structure for flow_apply_info
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."flow_apply_info";
CREATE TABLE "carmonitdb"."flow_apply_info" (
  "ID" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "BILL_OID" varchar(100) COLLATE "pg_catalog"."default",
  "BUSS_TYPE" varchar(100) COLLATE "pg_catalog"."default",
  "FLOW_RUID" varchar(100) COLLATE "pg_catalog"."default",
  "MSG_TITLE" varchar(400) COLLATE "pg_catalog"."default",
  "MSG_CONTEXT" text COLLATE "pg_catalog"."default",
  "MSG_TYPE" char(1) COLLATE "pg_catalog"."default",
  "MSG_URL" varchar(100) COLLATE "pg_catalog"."default",
  "APPLY_NAME" varchar(100) COLLATE "pg_catalog"."default",
  "CURRENT_OID" varchar(50) COLLATE "pg_catalog"."default",
  "PC_OID" varchar(50) COLLATE "pg_catalog"."default",
  "BACK_COL1" varchar(200) COLLATE "pg_catalog"."default",
  "BACK_COL2" varchar(100) COLLATE "pg_catalog"."default",
  "BACK_COL3" varchar(100) COLLATE "pg_catalog"."default",
  "FLOW_STATUS" varchar(50) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "entrust_info" varchar(2048) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."ID" IS '主键';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."BILL_OID" IS '单据OID';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."BUSS_TYPE" IS '业务类型-字典';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."FLOW_RUID" IS '流程实例ID';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."MSG_CONTEXT" IS '内容';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."MSG_TYPE" IS '消息类型(1:通知业务，2:办理业务)';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."MSG_URL" IS '处理的URL';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."APPLY_NAME" IS '申请人';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."CURRENT_OID" IS '当前节点OID(流程节点OID)';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."PC_OID" IS '批次OID';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."BACK_COL1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."BACK_COL2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."BACK_COL3" IS '备用字段3';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."FLOW_STATUS" IS '流程状态(1起草中2审批中3审批通过4退回修改5审批拒绝)';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."eps_id" IS '创建人所在科室';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."flow_apply_info"."entrust_info" IS '流程委托数据, json数组';
COMMENT ON TABLE "carmonitdb"."flow_apply_info" IS '我的申请';

-- ----------------------------
-- Table structure for flow_current_node
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."flow_current_node";
CREATE TABLE "carmonitdb"."flow_current_node" (
  "ID" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "FLOW_OID" varchar(50) COLLATE "pg_catalog"."default",
  "CURRENT_OID" varchar(50) COLLATE "pg_catalog"."default",
  "NODE_ORDER" int4,
  "NODE_KEY" varchar(50) COLLATE "pg_catalog"."default",
  "NODE_NAME" varchar(100) COLLATE "pg_catalog"."default",
  "CONFIG_TYPE" char(1) COLLATE "pg_catalog"."default",
  "CONFIG_ID" varchar(200) COLLATE "pg_catalog"."default",
  "CONFIG_NAME" varchar(200) COLLATE "pg_catalog"."default",
  "BILL_OID" varchar(100) COLLATE "pg_catalog"."default",
  "AUIT_EMP_OID" varchar(100) COLLATE "pg_catalog"."default",
  "AUIT_EMP_NAME" varchar(100) COLLATE "pg_catalog"."default",
  "BACK_COL1" varchar(100) COLLATE "pg_catalog"."default",
  "BACK_COL2" varchar(100) COLLATE "pg_catalog"."default",
  "BACK_COL3" varchar(100) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6)
)
;
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."ID" IS '主键';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."FLOW_OID" IS '流程OID';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."CURRENT_OID" IS '当前节点OID(流程节点OID)';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."NODE_ORDER" IS '节点顺序';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."NODE_KEY" IS '节点KEY';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."NODE_NAME" IS '节点名称';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."CONFIG_TYPE" IS '当前流程类型(字典：1人员2角色3其他)';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."CONFIG_ID" IS '节点配置id';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."CONFIG_NAME" IS '节点配置名称';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."BILL_OID" IS '单据OID';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."AUIT_EMP_OID" IS '处理人ID';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."AUIT_EMP_NAME" IS '处理人名称';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."BACK_COL1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."BACK_COL2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."BACK_COL3" IS '备用字段3';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."eps_id" IS '创建人所在科室';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."flow_current_node"."update_time" IS '更新时间';
COMMENT ON TABLE "carmonitdb"."flow_current_node" IS '流程_当前节点表';

-- ----------------------------
-- Table structure for flow_list
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."flow_list";
CREATE TABLE "carmonitdb"."flow_list" (
  "ID" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "BILL_OID" varchar(100) COLLATE "pg_catalog"."default",
  "BUSS_TYPE" varchar(100) COLLATE "pg_catalog"."default",
  "TASK_ID" varchar(100) COLLATE "pg_catalog"."default",
  "flow_ruid" varchar(100) COLLATE "pg_catalog"."default",
  "CURRENT_OID" varchar(50) COLLATE "pg_catalog"."default",
  "SH_USER" varchar(100) COLLATE "pg_catalog"."default",
  "SH_KEY" varchar(50) COLLATE "pg_catalog"."default",
  "SH_VALUE" varchar(50) COLLATE "pg_catalog"."default",
  "SH_CONTEXT" text COLLATE "pg_catalog"."default",
  "BACK_COL1" varchar(100) COLLATE "pg_catalog"."default",
  "BACK_COL2" varchar(100) COLLATE "pg_catalog"."default",
  "BACK_COL3" varchar(100) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6)
)
;
COMMENT ON COLUMN "carmonitdb"."flow_list"."ID" IS '主键';
COMMENT ON COLUMN "carmonitdb"."flow_list"."BILL_OID" IS '单据OID';
COMMENT ON COLUMN "carmonitdb"."flow_list"."BUSS_TYPE" IS '流程类型';
COMMENT ON COLUMN "carmonitdb"."flow_list"."TASK_ID" IS '任务ID';
COMMENT ON COLUMN "carmonitdb"."flow_list"."flow_ruid" IS '流程实例ID';
COMMENT ON COLUMN "carmonitdb"."flow_list"."CURRENT_OID" IS '当前节点OID(流程节点OID)';
COMMENT ON COLUMN "carmonitdb"."flow_list"."SH_USER" IS '审核人';
COMMENT ON COLUMN "carmonitdb"."flow_list"."SH_KEY" IS '审核结论KEY（T同意F拒绝R退回S提交）';
COMMENT ON COLUMN "carmonitdb"."flow_list"."SH_VALUE" IS '审核结论（T同意F拒绝R退回S提交）';
COMMENT ON COLUMN "carmonitdb"."flow_list"."SH_CONTEXT" IS '内容';
COMMENT ON COLUMN "carmonitdb"."flow_list"."BACK_COL1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."flow_list"."BACK_COL2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."flow_list"."BACK_COL3" IS '备用字段3';
COMMENT ON COLUMN "carmonitdb"."flow_list"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."flow_list"."eps_id" IS '创建人所在科室';
COMMENT ON COLUMN "carmonitdb"."flow_list"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."flow_list"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."flow_list"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."flow_list"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."flow_list"."update_time" IS '更新时间';
COMMENT ON TABLE "carmonitdb"."flow_list" IS '审核历史记录';

-- ----------------------------
-- Table structure for flow_message_dispose
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."flow_message_dispose";
CREATE TABLE "carmonitdb"."flow_message_dispose" (
  "ID" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "MID" varchar(50) COLLATE "pg_catalog"."default",
  "BUSS_ID" varchar(100) COLLATE "pg_catalog"."default",
  "BUSS_NAME" varchar(100) COLLATE "pg_catalog"."default",
  "MSG_STATUS" char(1) COLLATE "pg_catalog"."default",
  "HANG_TIME" timestamp(6),
  "DISPOSE_OTHER" varchar(100) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6)
)
;
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."ID" IS '主键';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."MID" IS '消息外键';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."BUSS_ID" IS '处理对象ID';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."BUSS_NAME" IS '处理对象名称, 业务流消息-处理人id';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."MSG_STATUS" IS '消息状态（1：已办理，2：未办理）';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."HANG_TIME" IS '处理时间';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."DISPOSE_OTHER" IS '其他';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."eps_id" IS '创建人所在科室';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."flow_message_dispose"."update_time" IS '更新时间';
COMMENT ON TABLE "carmonitdb"."flow_message_dispose" IS '系统消息处理人';

-- ----------------------------
-- Table structure for flow_message_info
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."flow_message_info";
CREATE TABLE "carmonitdb"."flow_message_info" (
  "ID" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "BILL_OID" varchar(100) COLLATE "pg_catalog"."default",
  "BUSS_TYPE" varchar(100) COLLATE "pg_catalog"."default",
  "FLOW_RUID" varchar(100) COLLATE "pg_catalog"."default",
  "MSG_TITLE" varchar(400) COLLATE "pg_catalog"."default",
  "MSG_CONTEXT" text COLLATE "pg_catalog"."default",
  "MSG_TYPE" char(1) COLLATE "pg_catalog"."default",
  "MSG_URL" varchar(100) COLLATE "pg_catalog"."default",
  "PC_OID" varchar(50) COLLATE "pg_catalog"."default",
  "APPLY_NAME" varchar(100) COLLATE "pg_catalog"."default",
  "BACK_COL1" varchar(100) COLLATE "pg_catalog"."default",
  "BACK_COL2" varchar(100) COLLATE "pg_catalog"."default",
  "BACK_COL3" varchar(100) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "message_no" varchar(64) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."ID" IS '主键';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."BILL_OID" IS '单据OID';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."BUSS_TYPE" IS '业务类型-字典';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."FLOW_RUID" IS '流程实例ID';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."MSG_CONTEXT" IS '内容';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."MSG_TYPE" IS '消息类型(1:通知业务，2:办理业务)';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."MSG_URL" IS '处理的URL';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."PC_OID" IS '批次OID';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."APPLY_NAME" IS '申请人';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."BACK_COL1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."BACK_COL2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."BACK_COL3" IS '备用字段3';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."eps_id" IS '创建人所在科室';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."flow_message_info"."message_no" IS '消息编号';
COMMENT ON TABLE "carmonitdb"."flow_message_info" IS '系统内部消息';

-- ----------------------------
-- Table structure for flow_name
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."flow_name";
CREATE TABLE "carmonitdb"."flow_name" (
  "ID" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "FLOW_KEY" varchar(100) COLLATE "pg_catalog"."default",
  "FLOW_TITLE" varchar(100) COLLATE "pg_catalog"."default",
  "FLOW_CONTEXT" text COLLATE "pg_catalog"."default",
  "BUSS_NAME" varchar(100) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8,
  "flow_business_type" varchar(8) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."flow_name"."ID" IS '主键';
COMMENT ON COLUMN "carmonitdb"."flow_name"."FLOW_KEY" IS '流程KEY';
COMMENT ON COLUMN "carmonitdb"."flow_name"."FLOW_TITLE" IS '流程名称';
COMMENT ON COLUMN "carmonitdb"."flow_name"."FLOW_CONTEXT" IS '内容';
COMMENT ON COLUMN "carmonitdb"."flow_name"."BUSS_NAME" IS '业务名称';
COMMENT ON COLUMN "carmonitdb"."flow_name"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."flow_name"."eps_id" IS '创建人所在科室';
COMMENT ON COLUMN "carmonitdb"."flow_name"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."flow_name"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."flow_name"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."flow_name"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."flow_name"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."flow_name"."tenant_id" IS '租户单位id';
COMMENT ON COLUMN "carmonitdb"."flow_name"."flow_business_type" IS '流程业务类型';
COMMENT ON TABLE "carmonitdb"."flow_name" IS '流程名称';

-- ----------------------------
-- Table structure for flow_template
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."flow_template";
CREATE TABLE "carmonitdb"."flow_template" (
  "ID" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "FLOW_OID" varchar(50) COLLATE "pg_catalog"."default",
  "FLOW_TYPE" char(1) COLLATE "pg_catalog"."default",
  "NODE_ORDER" int4,
  "NODE_KEY" varchar(50) COLLATE "pg_catalog"."default",
  "NODE_NAME" varchar(100) COLLATE "pg_catalog"."default",
  "NEXT_NODE_OID" varchar(50) COLLATE "pg_catalog"."default",
  "PREVIOUS_NODE_OID" varchar(50) COLLATE "pg_catalog"."default",
  "RETURN_NUM" int4,
  "RETURN_NODE_OID" varchar(50) COLLATE "pg_catalog"."default",
  "CONFIG_CONDTION" varchar(100) COLLATE "pg_catalog"."default",
  "CONFIG_TYPE" char(1) COLLATE "pg_catalog"."default",
  "CONFIG_ID" varchar(200) COLLATE "pg_catalog"."default",
  "CONFIG_NAME" varchar(200) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6)
)
;
COMMENT ON COLUMN "carmonitdb"."flow_template"."ID" IS '主键';
COMMENT ON COLUMN "carmonitdb"."flow_template"."FLOW_OID" IS '流程OID';
COMMENT ON COLUMN "carmonitdb"."flow_template"."FLOW_TYPE" IS '当前流程类型(字典：1正常流程2会签流程)';
COMMENT ON COLUMN "carmonitdb"."flow_template"."NODE_ORDER" IS '节点顺序';
COMMENT ON COLUMN "carmonitdb"."flow_template"."NODE_KEY" IS '节点KEY';
COMMENT ON COLUMN "carmonitdb"."flow_template"."NODE_NAME" IS '节点名称';
COMMENT ON COLUMN "carmonitdb"."flow_template"."NEXT_NODE_OID" IS '下一节点OID(-1为当前为最后一个节点)';
COMMENT ON COLUMN "carmonitdb"."flow_template"."PREVIOUS_NODE_OID" IS '上一节点OID(0为开始节点)';
COMMENT ON COLUMN "carmonitdb"."flow_template"."RETURN_NUM" IS '驳回到第几步 0 是发起人';
COMMENT ON COLUMN "carmonitdb"."flow_template"."RETURN_NODE_OID" IS '驳回节点OID';
COMMENT ON COLUMN "carmonitdb"."flow_template"."CONFIG_CONDTION" IS '节点配置条件';
COMMENT ON COLUMN "carmonitdb"."flow_template"."CONFIG_TYPE" IS '当前流程类型(字典：1人员2角色3其他)';
COMMENT ON COLUMN "carmonitdb"."flow_template"."CONFIG_ID" IS '节点配置id';
COMMENT ON COLUMN "carmonitdb"."flow_template"."CONFIG_NAME" IS '节点配置名称';
COMMENT ON COLUMN "carmonitdb"."flow_template"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."flow_template"."eps_id" IS '创建人所在科室';
COMMENT ON COLUMN "carmonitdb"."flow_template"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."flow_template"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."flow_template"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."flow_template"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."flow_template"."update_time" IS '更新时间';
COMMENT ON TABLE "carmonitdb"."flow_template" IS '流程节点';

-- ----------------------------
-- Table structure for gantry_car
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."gantry_car";
CREATE TABLE "carmonitdb"."gantry_car" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "car_num" int4,
  "in_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "in_station" varchar(100) COLLATE "pg_catalog"."default",
  "in_time" timestamp(6),
  "gantry_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "gantryt_station" varchar(100) COLLATE "pg_catalog"."default",
  "gantry_time" timestamp(6),
  "file_ids" varchar(500) COLLATE "pg_catalog"."default",
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."gantry_car"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."car_num" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."in_station_id" IS '入口站id';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."in_station" IS '入口站';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."in_time" IS '通行时间';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."gantry_station_id" IS '门架id';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."gantryt_station" IS '门架名称';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."gantry_time" IS '经过时间';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."file_ids" IS '图片(附件ids)';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."gantry_car"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."gantry_car" IS '门架拍识查询';

-- ----------------------------
-- Table structure for gantry_trade_info
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."gantry_trade_info";
CREATE TABLE "carmonitdb"."gantry_trade_info" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "car_no" varchar(100) COLLATE "pg_catalog"."default",
  "car_type" varchar(50) COLLATE "pg_catalog"."default",
  "car_vehicle" varchar(50) COLLATE "pg_catalog"."default",
  "car_num" int4,
  "in_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "in_station" varchar(100) COLLATE "pg_catalog"."default",
  "in_time" timestamp(6),
  "out_station_id" varchar(100) COLLATE "pg_catalog"."default",
  "out_station" varchar(100) COLLATE "pg_catalog"."default",
  "out_time" timestamp(6),
  "charge_type" varchar(10) COLLATE "pg_catalog"."default",
  "amount" numeric(19,2),
  "back_col1" varchar(100) COLLATE "pg_catalog"."default",
  "back_col2" varchar(100) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "status" varchar(10) COLLATE "pg_catalog"."default",
  "sort" int4,
  "eps_id" int8,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" int8,
  "create_time" timestamp(6),
  "update_by" int8,
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."car_no" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."car_type" IS '车型';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."car_vehicle" IS '车种';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."car_num" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."in_station_id" IS '入门架id';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."in_station" IS '入门架';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."in_time" IS '入门时间';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."out_station_id" IS '出口门架id';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."out_station" IS '出口门架';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."out_time" IS '出口时间';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."charge_type" IS '交易类型（字典：1出口交易2逃费补缴）';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."amount" IS '收费金额';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."back_col1" IS '备用字段1';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."back_col2" IS '备用字段2';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."status" IS '状态（0正常1停用）';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."eps_id" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."del_flag" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."create_by" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."update_by" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."gantry_trade_info"."tenant_id" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."gantry_trade_info" IS '门架交易查询';

-- ----------------------------
-- Table structure for gen_table
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."gen_table";
CREATE TABLE "carmonitdb"."gen_table" (
  "table_id" int8 NOT NULL,
  "table_name" varchar(200) COLLATE "pg_catalog"."default",
  "table_comment" varchar(500) COLLATE "pg_catalog"."default",
  "sub_table_name" varchar(64) COLLATE "pg_catalog"."default",
  "sub_table_fk_name" varchar(64) COLLATE "pg_catalog"."default",
  "class_name" varchar(100) COLLATE "pg_catalog"."default",
  "tpl_category" varchar(200) COLLATE "pg_catalog"."default",
  "package_name" varchar(100) COLLATE "pg_catalog"."default",
  "module_name" varchar(30) COLLATE "pg_catalog"."default",
  "business_name" varchar(30) COLLATE "pg_catalog"."default",
  "function_name" varchar(50) COLLATE "pg_catalog"."default",
  "function_author" varchar(50) COLLATE "pg_catalog"."default",
  "gen_type" char(1) COLLATE "pg_catalog"."default",
  "gen_path" varchar(200) COLLATE "pg_catalog"."default",
  "options" varchar(1000) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "remark" varchar(500) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."gen_table"."table_id" IS '编号';
COMMENT ON COLUMN "carmonitdb"."gen_table"."table_name" IS '表名称';
COMMENT ON COLUMN "carmonitdb"."gen_table"."table_comment" IS '表描述';
COMMENT ON COLUMN "carmonitdb"."gen_table"."sub_table_name" IS '关联子表的表名';
COMMENT ON COLUMN "carmonitdb"."gen_table"."sub_table_fk_name" IS '子表关联的外键名';
COMMENT ON COLUMN "carmonitdb"."gen_table"."class_name" IS '实体类名称';
COMMENT ON COLUMN "carmonitdb"."gen_table"."tpl_category" IS '使用的模板（crud单表操作 tree树表操作）';
COMMENT ON COLUMN "carmonitdb"."gen_table"."package_name" IS '生成包路径';
COMMENT ON COLUMN "carmonitdb"."gen_table"."module_name" IS '生成模块名';
COMMENT ON COLUMN "carmonitdb"."gen_table"."business_name" IS '生成业务名';
COMMENT ON COLUMN "carmonitdb"."gen_table"."function_name" IS '生成功能名';
COMMENT ON COLUMN "carmonitdb"."gen_table"."function_author" IS '生成功能作者';
COMMENT ON COLUMN "carmonitdb"."gen_table"."gen_type" IS '生成代码方式（0zip压缩包 1自定义路径）';
COMMENT ON COLUMN "carmonitdb"."gen_table"."gen_path" IS '生成路径（不填默认项目路径）';
COMMENT ON COLUMN "carmonitdb"."gen_table"."options" IS '其它生成选项';
COMMENT ON COLUMN "carmonitdb"."gen_table"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."gen_table"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."gen_table"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."gen_table"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."gen_table"."remark" IS '备注';
COMMENT ON TABLE "carmonitdb"."gen_table" IS '代码生成业务表';

-- ----------------------------
-- Table structure for gen_table_column
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."gen_table_column";
CREATE TABLE "carmonitdb"."gen_table_column" (
  "column_id" int8 NOT NULL,
  "table_id" varchar(64) COLLATE "pg_catalog"."default",
  "column_name" varchar(200) COLLATE "pg_catalog"."default",
  "column_comment" varchar(500) COLLATE "pg_catalog"."default",
  "column_type" varchar(100) COLLATE "pg_catalog"."default",
  "java_type" varchar(500) COLLATE "pg_catalog"."default",
  "java_field" varchar(200) COLLATE "pg_catalog"."default",
  "is_pk" char(1) COLLATE "pg_catalog"."default",
  "is_increment" char(1) COLLATE "pg_catalog"."default",
  "is_required" char(1) COLLATE "pg_catalog"."default",
  "is_insert" char(1) COLLATE "pg_catalog"."default",
  "is_edit" char(1) COLLATE "pg_catalog"."default",
  "is_list" char(1) COLLATE "pg_catalog"."default",
  "is_query" char(1) COLLATE "pg_catalog"."default",
  "query_type" varchar(200) COLLATE "pg_catalog"."default",
  "html_type" varchar(200) COLLATE "pg_catalog"."default",
  "dict_type" varchar(200) COLLATE "pg_catalog"."default",
  "sort" int4,
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "link_table_id" int8,
  "single_selection" varchar(8) COLLATE "pg_catalog"."default",
  "multiple_selections" varchar(8) COLLATE "pg_catalog"."default",
  "dialog_search_column_ids" varchar(1024) COLLATE "pg_catalog"."default",
  "dialog_list_column_ids" varchar(1024) COLLATE "pg_catalog"."default",
  "field_map_string" varchar(2048) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."column_id" IS '编号';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."table_id" IS '归属表编号';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."column_name" IS '列名称';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."column_comment" IS '列描述';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."column_type" IS '列类型';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."java_type" IS 'JAVA类型';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."java_field" IS 'JAVA字段名';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."is_pk" IS '是否主键（1是）';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."is_increment" IS '是否自增（1是）';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."is_required" IS '是否必填（1是）';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."is_insert" IS '是否为插入字段（1是）';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."is_edit" IS '是否编辑字段（1是）';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."is_list" IS '是否列表字段（1是）';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."is_query" IS '是否查询字段（1是）';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."query_type" IS '查询方式（等于、不等于、大于、小于、范围）';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."html_type" IS '显示类型（文本框、文本域、下拉框、复选框、单选框、日期控件）';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."dict_type" IS '字典类型';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."sort" IS '排序';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."link_table_id" IS '关联表id';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."single_selection" IS '是否生成 单选 Dialog, 0 => 不生成, 1 => 生成';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."multiple_selections" IS '是否生成 多选 Dialog, 0 => 不生成, 1 => 生成';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."dialog_search_column_ids" IS 'dialog 搜索字段ids, 多个使用逗号拼接';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."dialog_list_column_ids" IS 'dialog 列表字段ids, 多个使用逗号拼接';
COMMENT ON COLUMN "carmonitdb"."gen_table_column"."field_map_string" IS '字段映射 规则 : 当前表字段id:关联表映射id, 当前表字段id:关联表映射id .......';
COMMENT ON TABLE "carmonitdb"."gen_table_column" IS '代码生成业务表字段';

-- ----------------------------
-- Table structure for geometry
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."geometry";
CREATE TABLE "carmonitdb"."geometry" (
  "id" int8 NOT NULL,
  "lxbh" varchar(255) COLLATE "pg_catalog"."default",
  "lxfx" varchar(255) COLLATE "pg_catalog"."default",
  "qdzh" float4,
  "zdzh" float4,
  "paths" text COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."geometry"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."geometry"."lxbh" IS '路线编号';
COMMENT ON COLUMN "carmonitdb"."geometry"."lxfx" IS '路线方向';
COMMENT ON COLUMN "carmonitdb"."geometry"."qdzh" IS '起点桩号';
COMMENT ON COLUMN "carmonitdb"."geometry"."zdzh" IS '终点桩号';
COMMENT ON COLUMN "carmonitdb"."geometry"."paths" IS '经纬度';
COMMENT ON TABLE "carmonitdb"."geometry" IS '路线经纬度';

-- ----------------------------
-- Table structure for ods_cxzt_fwqclls
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_cxzt_fwqclls";
CREATE TABLE "carmonitdb"."ods_cxzt_fwqclls" (
  "big_id" int8 NOT NULL,
  "datauuid" varchar(50) COLLATE "pg_catalog"."default",
  "targetpicurl" text COLLATE "pg_catalog"."default",
  "vehiclebrand" varchar(128) COLLATE "pg_catalog"."default",
  "platepicurl" text COLLATE "pg_catalog"."default",
  "rollvehiclestype" varchar(64) COLLATE "pg_catalog"."default",
  "plateno" varchar(64) COLLATE "pg_catalog"."default",
  "directionname" varchar(64) COLLATE "pg_catalog"."default",
  "platetype" varchar(64) COLLATE "pg_catalog"."default",
  "dangmark" varchar(16) COLLATE "pg_catalog"."default",
  "crosstime" timestamp(6),
  "axles" varchar(128) COLLATE "pg_catalog"."default",
  "devicename" varchar(128) COLLATE "pg_catalog"."default",
  "ipaddress" varchar(64) COLLATE "pg_catalog"."default",
  "servicename" varchar(128) COLLATE "pg_catalog"."default",
  "vehicletype" varchar(64) COLLATE "pg_catalog"."default",
  "load_time" varchar(32) COLLATE "pg_catalog"."default",
  "grade_level" varchar(64) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."targetpicurl" IS '抓拍照片url';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."vehiclebrand" IS '车辆品牌';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."platepicurl" IS '车牌照片';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."rollvehiclestype" IS '车类型';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."plateno" IS '车牌';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."directionname" IS '方向名称';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."platetype" IS '车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."dangmark" IS '是否危化品车';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."crosstime" IS '通过时间（分区字段）';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."axles" IS '坐标';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."devicename" IS '设备名称';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."ipaddress" IS 'IP地址';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."servicename" IS '服务区名称';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."vehicletype" IS '车辆类型';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."load_time" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_cxzt_fwqclls"."grade_level" IS '分类分级';
COMMENT ON TABLE "carmonitdb"."ods_cxzt_fwqclls" IS '服务区车辆流水';

-- ----------------------------
-- Table structure for ods_lwzxsfsj_fee_gantry_fusion_01
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01";
CREATE TABLE "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01" (
  "big_id" varchar(255) COLLATE "pg_catalog"."default" NOT NULL,
  "actualfeeclass" varchar(50) COLLATE "pg_catalog"."default",
  "axlecount" int4,
  "createtime" timestamp(6),
  "discountfee" int4,
  "electricalpercentage" int4,
  "enaxlecount" int4,
  "entime" timestamp(6),
  "entolllanehex" varchar(100) COLLATE "pg_catalog"."default",
  "entolllaneid" varchar(100) COLLATE "pg_catalog"."default",
  "entollstationid" varchar(100) COLLATE "pg_catalog"."default",
  "entollstationname" text COLLATE "pg_catalog"."default",
  "envehicleclass" int4,
  "envehicleid" varchar(100) COLLATE "pg_catalog"."default",
  "envehicleidcolor" varchar(50) COLLATE "pg_catalog"."default",
  "envehicletype" int4,
  "enweight" int4,
  "entryoperatorid" varchar(100) COLLATE "pg_catalog"."default",
  "extime" timestamp(6),
  "extolllaneid" varchar(100) COLLATE "pg_catalog"."default",
  "extollstationid" varchar(100) COLLATE "pg_catalog"."default",
  "extollstationname" varchar(100) COLLATE "pg_catalog"."default",
  "exvehicleclass" int4,
  "exvehicleid" varchar(100) COLLATE "pg_catalog"."default",
  "exvehicletype" int4,
  "exweight" int4,
  "exitid" text COLLATE "pg_catalog"."default",
  "fee" int4,
  "feeboardplay" varchar(50) COLLATE "pg_catalog"."default",
  "feemileage" int4,
  "feerate" varchar(50) COLLATE "pg_catalog"."default",
  "fusiondesc" text COLLATE "pg_catalog"."default",
  "fusionflag" text COLLATE "pg_catalog"."default",
  "id" text COLLATE "pg_catalog"."default",
  "identification" text COLLATE "pg_catalog"."default",
  "identifyvehicleid" text COLLATE "pg_catalog"."default",
  "identifyvehicleidcolor" text COLLATE "pg_catalog"."default",
  "lanetype" text COLLATE "pg_catalog"."default",
  "mediano" text COLLATE "pg_catalog"."default",
  "mediatype" text COLLATE "pg_catalog"."default",
  "nocardcount" int4,
  "obuid" text COLLATE "pg_catalog"."default",
  "obusign" text COLLATE "pg_catalog"."default",
  "obutotalamount" int4,
  "obutotaldiscountamount" int4,
  "operid" text COLLATE "pg_catalog"."default",
  "params" text COLLATE "pg_catalog"."default",
  "passid" text COLLATE "pg_catalog"."default",
  "paycardid" text COLLATE "pg_catalog"."default",
  "payfee" int4,
  "paytype" varchar(100) COLLATE "pg_catalog"."default",
  "provfee" int4,
  "provtranscount" int4,
  "provincecount" int4,
  "receivetime" timestamp(6),
  "shift" text COLLATE "pg_catalog"."default",
  "shortfee" int4,
  "shortfeemileage" int4,
  "signstatus" text COLLATE "pg_catalog"."default",
  "spcrateversion" text COLLATE "pg_catalog"."default",
  "specialtype" text COLLATE "pg_catalog"."default",
  "splitprovince" text COLLATE "pg_catalog"."default",
  "tac" text COLLATE "pg_catalog"."default",
  "terminalno" text COLLATE "pg_catalog"."default",
  "terminaltransno" text COLLATE "pg_catalog"."default",
  "transfee" int4,
  "transpaytype" text COLLATE "pg_catalog"."default",
  "transtype" text COLLATE "pg_catalog"."default",
  "vehiclesign" text COLLATE "pg_catalog"."default",
  "vehiclesignid" text COLLATE "pg_catalog"."default",
  "vid" text COLLATE "pg_catalog"."default",
  "load_time" timestamp(6),
  "grade_level" int4
)
;
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."actualfeeclass" IS '实际计费方式';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."axlecount" IS '车轴数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."createtime" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."discountfee" IS '优惠金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."electricalpercentage" IS '单片式OBU/CPC卡电量百分比';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."enaxlecount" IS '入口车轴数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."entime" IS '入站时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."entolllanehex" IS '入口车道hex';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."entolllaneid" IS '入口车道ID';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."entollstationid" IS '入口收费站编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."entollstationname" IS '入口收费站名称';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."envehicleclass" IS '入口车种';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."envehicleid" IS '入口车牌号+车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."envehicleidcolor" IS '入口车牌号+颜色';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."envehicletype" IS '入口车型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."enweight" IS '入口称重';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."entryoperatorid" IS '入口操作人员id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."extime" IS '出站时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."extolllaneid" IS '出口车道号编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."extollstationid" IS '出口收费站编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."extollstationname" IS '出口收费站名称';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."exvehicleclass" IS '出口车种';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."exvehicleid" IS '出口车牌号+车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."exvehicletype" IS '出口车型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."exweight" IS '出口称重';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."exitid" IS '出口id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."fee" IS '费用';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."feeboardplay" IS '费显显示信息';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."feemileage" IS '收费里程';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."feerate" IS '交易金额占比';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."fusiondesc" IS '融合描述';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."fusionflag" IS '融合标识,';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."id" IS 'ID';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."identification" IS '开票标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."identifyvehicleid" IS '出口识别车牌号+车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."identifyvehicleidcolor" IS '出口识别车牌号+颜色';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."lanetype" IS '出口车道类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."mediano" IS '介质编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."mediatype" IS '通行介质';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."nocardcount" IS '标签无卡累计次数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."obuid" IS 'OBU序号编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."obusign" IS 'OBU 单/双片标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."obutotalamount" IS '0BU 总累计交易金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."obutotaldiscountamount" IS 'OBU累计优惠后通行费金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."operid" IS '操作id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."params" IS '参数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."passid" IS '通行id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."paycardid" IS '支付id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."payfee" IS '应收总额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."paytype" IS '支付类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."provtranscount" IS '本省交易成功次数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."provincecount" IS '通行省份个数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."receivetime" IS '接收时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."shift" IS '工班号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."shortfee" IS '最短收费金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."shortfeemileage" IS '最短路径里程数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."signstatus" IS '标记状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."spcrateversion" IS '全网最小费额费率版本号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."specialtype" IS '特殊类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."splitprovince" IS '多条省内交易信息';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."tac" IS 'TAC码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."terminalno" IS '终端机编号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."terminaltransno" IS 'PSAM卡脱机交易序列号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."transfee" IS '卡面扣费金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."transpaytype" IS '交易支付类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."transtype" IS '交易类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."vehiclesign" IS '车辆识别标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."vehiclesignid" IS '车牌识别流水号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."vid" IS '车牌号ID';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."load_time" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01"."grade_level" IS '分类分级';
COMMENT ON TABLE "carmonitdb"."ods_lwzxsfsj_fee_gantry_fusion_01" IS '交易流水';

-- ----------------------------
-- Table structure for ods_lwzxsfsj_fee_records_01
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_lwzxsfsj_fee_records_01";
CREATE TABLE "carmonitdb"."ods_lwzxsfsj_fee_records_01" (
  "big_id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "algorithmidentifier" varchar(100) COLLATE "pg_catalog"."default",
  "antennaid" varchar(100) COLLATE "pg_catalog"."default",
  "axlecount" int4,
  "balanceafter" numeric(18,2),
  "balancebefore" numeric(18,2),
  "cardfeesumafter" numeric(18,2),
  "cardfeesumbefore" numeric(18,2),
  "computerorder" varchar(100) COLLATE "pg_catalog"."default",
  "consumetime" int4,
  "cpucardid" varchar(100) COLLATE "pg_catalog"."default",
  "cpucardtype" varchar(100) COLLATE "pg_catalog"."default",
  "cpuenddate" varchar(20) COLLATE "pg_catalog"."default",
  "cpuissueid" varchar(100) COLLATE "pg_catalog"."default",
  "cpunetid" varchar(100) COLLATE "pg_catalog"."default",
  "cpustartdate" varchar(20) COLLATE "pg_catalog"."default",
  "cpuvehicleplate" varchar(100) COLLATE "pg_catalog"."default",
  "cpuvehicletype" varchar(100) COLLATE "pg_catalog"."default",
  "cpuversion" varchar(100) COLLATE "pg_catalog"."default",
  "dealstatus" varchar(100) COLLATE "pg_catalog"."default",
  "discountfee" numeric(18,2),
  "discountfeegroup" text COLLATE "pg_catalog"."default",
  "enlanetype" varchar(100) COLLATE "pg_catalog"."default",
  "entime" timestamp(6),
  "entolllaneid" varchar(100) COLLATE "pg_catalog"."default",
  "entollstationhex" varchar(100) COLLATE "pg_catalog"."default",
  "fee" numeric(18,2),
  "feecalcresult" text COLLATE "pg_catalog"."default",
  "feecalcspecial" varchar(100) COLLATE "pg_catalog"."default",
  "feecalcspecials" text COLLATE "pg_catalog"."default",
  "feegroup" text COLLATE "pg_catalog"."default",
  "feeinfo1" text COLLATE "pg_catalog"."default",
  "feeinfo2" text COLLATE "pg_catalog"."default",
  "feeinfo3" text COLLATE "pg_catalog"."default",
  "feemileage" numeric(18,2),
  "feeprovbeginhex" varchar(100) COLLATE "pg_catalog"."default",
  "feespare1" varchar(100) COLLATE "pg_catalog"."default",
  "feespare2" varchar(100) COLLATE "pg_catalog"."default",
  "feevehicletype" varchar(100) COLLATE "pg_catalog"."default",
  "gantryhex" varchar(100) COLLATE "pg_catalog"."default",
  "gantryhexopposite" varchar(100) COLLATE "pg_catalog"."default",
  "gantryid" varchar(100) COLLATE "pg_catalog"."default",
  "gantryordernum" int4,
  "gantrytype" varchar(100) COLLATE "pg_catalog"."default",
  "holidaystate" varchar(100) COLLATE "pg_catalog"."default",
  "hourbatchno" varchar(100) COLLATE "pg_catalog"."default",
  "keyversion" varchar(100) COLLATE "pg_catalog"."default",
  "lastgantryhex" varchar(100) COLLATE "pg_catalog"."default",
  "lastgantrytime" timestamp(6),
  "matchstatus" varchar(100) COLLATE "pg_catalog"."default",
  "mediatype" varchar(100) COLLATE "pg_catalog"."default",
  "nocardtimesafter" int4,
  "nocardtimesbefore" int4,
  "obuelectrical" int4,
  "obuenddate" varchar(20) COLLATE "pg_catalog"."default",
  "obufeesumafter" numeric(18,2),
  "obufeesumbefore" numeric(18,2),
  "obuinfotyperead" varchar(100) COLLATE "pg_catalog"."default",
  "obuinfotypewrite" varchar(100) COLLATE "pg_catalog"."default",
  "obuissueid" varchar(100) COLLATE "pg_catalog"."default",
  "obulastgantryhex" varchar(100) COLLATE "pg_catalog"."default",
  "obulastgantrytime" timestamp(6),
  "obumac" varchar(100) COLLATE "pg_catalog"."default",
  "obumileageafter" numeric(18,2),
  "obumileagebefore" numeric(18,2),
  "obupassstate" varchar(100) COLLATE "pg_catalog"."default",
  "obupayfeesumafter" numeric(18,2),
  "obupayfeesumbefore" numeric(18,2),
  "obuprovfeesumafter" numeric(18,2),
  "obuprovfeesumbefore" numeric(18,2),
  "obuprovpayfeesumafter" numeric(18,2),
  "obuprovpayfeesumbefore" numeric(18,2),
  "obuprovtradesuccnumafter" int4,
  "obuprovtradesuccnumbefore" int4,
  "obusign" varchar(100) COLLATE "pg_catalog"."default",
  "obusn" varchar(100) COLLATE "pg_catalog"."default",
  "obustartdate" varchar(20) COLLATE "pg_catalog"."default",
  "obustate" varchar(100) COLLATE "pg_catalog"."default",
  "obutotaltradesuccnumafter" int4,
  "obutotaltradesuccnumbefore" int4,
  "obutraderesult" varchar(100) COLLATE "pg_catalog"."default",
  "obuvehicleplate" varchar(100) COLLATE "pg_catalog"."default",
  "obuvehicletype" varchar(100) COLLATE "pg_catalog"."default",
  "obuversion" varchar(100) COLLATE "pg_catalog"."default",
  "params" text COLLATE "pg_catalog"."default",
  "passid" varchar(100) COLLATE "pg_catalog"."default",
  "passstate" varchar(100) COLLATE "pg_catalog"."default",
  "pathfitflag" varchar(100) COLLATE "pg_catalog"."default",
  "payfee" numeric(18,2),
  "payfeegroup" text COLLATE "pg_catalog"."default",
  "pcrsuversion" varchar(100) COLLATE "pg_catalog"."default",
  "provminfee" numeric(18,2),
  "provincenumafter" int4,
  "provincenumbefore" int4,
  "ratecompute" varchar(100) COLLATE "pg_catalog"."default",
  "ratefitcount" int4,
  "rateversion" varchar(100) COLLATE "pg_catalog"."default",
  "readciphertextverify" varchar(100) COLLATE "pg_catalog"."default",
  "receivetime" timestamp(6),
  "servicetype" varchar(100) COLLATE "pg_catalog"."default",
  "stationdbtime" timestamp(6),
  "stationdealtime" timestamp(6),
  "stationmatchtime" timestamp(6),
  "stationvalidtime" timestamp(6),
  "tac" varchar(100) COLLATE "pg_catalog"."default",
  "terminalno" varchar(100) COLLATE "pg_catalog"."default",
  "terminaltransno" varchar(100) COLLATE "pg_catalog"."default",
  "tollintervalid" text COLLATE "pg_catalog"."default",
  "tollintervalsign" varchar(100) COLLATE "pg_catalog"."default",
  "totalweight" numeric(18,2),
  "tradeid" varchar(100) COLLATE "pg_catalog"."default",
  "tradereadciphertext" text COLLATE "pg_catalog"."default",
  "traderesult" varchar(100) COLLATE "pg_catalog"."default",
  "tradetype" varchar(100) COLLATE "pg_catalog"."default",
  "tradewriteciphertext" text COLLATE "pg_catalog"."default",
  "transfee" numeric(18,2),
  "transno" varchar(100) COLLATE "pg_catalog"."default",
  "transtime" timestamp(6),
  "transtype" varchar(100) COLLATE "pg_catalog"."default",
  "validstatus" varchar(100) COLLATE "pg_catalog"."default",
  "vehicleclass" varchar(100) COLLATE "pg_catalog"."default",
  "vehiclehight" numeric(18,2),
  "vehiclelength" numeric(18,2),
  "vehicleplate" varchar(100) COLLATE "pg_catalog"."default",
  "vehicleseat" varchar(100) COLLATE "pg_catalog"."default",
  "vehiclesign" varchar(100) COLLATE "pg_catalog"."default",
  "vehicletype" varchar(100) COLLATE "pg_catalog"."default",
  "vehicleusertype" varchar(100) COLLATE "pg_catalog"."default",
  "vehiclewidth" numeric(18,2),
  "verifycode" varchar(100) COLLATE "pg_catalog"."default",
  "load_time" timestamp(6),
  "grade_level" int4,
  "readcipherverify" text COLLATE "pg_catalog"."default",
  "tradewritecipher" text COLLATE "pg_catalog"."default",
  "tradereadcipher" text COLLATE "pg_catalog"."default",
  "cid" varchar(64) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."algorithmidentifier" IS '算法标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."antennaid" IS '天线ID编号(天线头编号)';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."axlecount" IS '车轴数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."balanceafter" IS '交易后余额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."balancebefore" IS '交易前余额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cardfeesumafter" IS '本次交易后卡片累计金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cardfeesumbefore" IS '本次交易前卡片累计金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."computerorder" IS '控制器序号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."consumetime" IS '交易耗时（单位：ms）';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cpucardid" IS 'CPU卡编号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cpucardtype" IS 'CPU卡类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cpuenddate" IS 'CPU截止日期';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cpuissueid" IS 'CPU卡片发行方标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cpunetid" IS 'CPU卡片网络编号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cpustartdate" IS 'CPU起始日期';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cpuvehicleplate" IS 'CPU 内车牌号码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cpuvehicletype" IS 'CPU内车型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cpuversion" IS 'CPU用户卡版本号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."dealstatus" IS '处理状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."discountfee" IS '优惠金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."discountfeegroup" IS '优惠金额组合';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."enlanetype" IS '入口车道类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."entime" IS '进站时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."entolllaneid" IS '进站收费站车道号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."entollstationhex" IS '进站收费站hex编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."fee" IS '费用';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feecalcresult" IS '计费模块响应计费结果';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feecalcspecial" IS '计费接口特情值';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feecalcspecials" IS '计费特情值组合';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feegroup" IS '交易金额组合';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feeinfo1" IS '计费信息1';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feeinfo2" IS '计费信息2';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feeinfo3" IS '计费信息3';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feemileage" IS '收费里程';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feeprovbeginhex" IS '本省计费起点';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feespare1" IS '计费协议保留字段1';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feespare2" IS '计费协议保留字段2';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."feevehicletype" IS '计费车型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."gantryhex" IS '门架Hex值';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."gantryhexopposite" IS '对向门架Hex值';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."gantryid" IS '门架编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."gantryordernum" IS '门架顺序号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."gantrytype" IS '门架类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."holidaystate" IS '节假日状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."hourbatchno" IS '小时批次号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."keyversion" IS '消费密钥版本号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."lastgantryhex" IS '上一个门架的hex编号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."lastgantrytime" IS '通过上一个门架的时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."matchstatus" IS '匹配状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."mediatype" IS '通行介质类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."nocardtimesafter" IS '本次交易后累计无卡次数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."nocardtimesbefore" IS '本次交易前累计无卡次数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuelectrical" IS 'OBU/CPC卡电量百分比';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuenddate" IS 'OBU/CPC截止日期';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obufeesumafter" IS '本次交易后标签累计实收金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obufeesumbefore" IS '本次交易前标签累计实收金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuinfotyperead" IS '读取标签入口信息类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuinfotypewrite" IS '本次写入标签入口信息类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuissueid" IS 'OBU/CPC发行方标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obulastgantryhex" IS 'OBU中上一个门架HEX';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obulastgantrytime" IS 'OBU中通过上一个门架时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obumac" IS 'OBU /CPC物理地址';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obumileageafter" IS '本次交易后标签累计里程';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obumileagebefore" IS '本次交易前标签累计里程';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obupassstate" IS '标签入口状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obupayfeesumafter" IS '本次交易后标签累计应收金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obupayfeesumbefore" IS '本次交易前标签累计应收金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuprovfeesumafter" IS '本次交易后标签累计金额（省内）';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuprovfeesumbefore" IS '本次交易前标签累计金额 （省内）';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuprovpayfeesumafter" IS '本次交易后标签累计应收金额（省内）';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuprovpayfeesumbefore" IS '本次交易前标签累计应收金额（省内）';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuprovtradesuccnumafter" IS '省内本次交易后标签累计写入成功数量';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuprovtradesuccnumbefore" IS '省内本次交易前标签累计写入成功数量';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obusign" IS 'OBU 单/双片标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obusn" IS 'OBU/CPC序号编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obustartdate" IS 'OBU/CPC起始日期';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obustate" IS 'OBU/CPC状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obutotaltradesuccnumafter" IS '本次交易后标签累计写入成功总量';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obutotaltradesuccnumbefore" IS '本次交易前标签累计写入成功总量';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obutraderesult" IS '标签写入结果';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuvehicleplate" IS 'obu车牌';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuvehicletype" IS 'obu车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."obuversion" IS 'OBU/CPC版本号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."passid" IS '通行id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."passstate" IS '通行状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."pathfitflag" IS '本次计费拟合结果标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."payfee" IS '应收金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."payfeegroup" IS '应收金额组合';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."pcrsuversion" IS 'PC-RSU接口协议版本号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."provminfee" IS '本省累计通行金额参考';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."provincenumafter" IS '本次交易后累计省份数量';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."provincenumbefore" IS '本次交易前累计省份数量';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."ratecompute" IS '计费模块计费模式';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."ratefitcount" IS '计费模块拟合点总数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."rateversion" IS '计费模块和计费参数版本号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."readciphertextverify" IS '本次交易读取的EF04加密摘要验证结果';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."receivetime" IS '接收时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."servicetype" IS '交易的服务类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."stationdbtime" IS '门架后台入库时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."stationdealtime" IS '门架后台处理时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."stationmatchtime" IS '门架后台匹配时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."stationvalidtime" IS '门架后台去重时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."tac" IS 'TAC码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."terminalno" IS '终端机编号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."terminaltransno" IS 'PSAM卡脱机交易序列号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."tollintervalid" IS '收费单元编号组合';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."tollintervalsign" IS '收费单元处理标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."totalweight" IS '车货总重';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."tradeid" IS '计费交易编号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."tradereadciphertext" IS '本次交易读取的EF04加密摘要';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."traderesult" IS '卡片复合交易结果';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."tradetype" IS '交易类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."tradewriteciphertext" IS '本次交易生成的EF04加密摘要';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."transfee" IS '卡面扣费金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."transno" IS 'IC卡交易序号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."transtime" IS '计费交易时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."transtype" IS '交易类型标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."validstatus" IS '去重状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."vehicleclass" IS '车种';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."vehiclehight" IS '车高';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."vehiclelength" IS '车长';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."vehicleplate" IS '车牌号+类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."vehicleseat" IS '车辆座位数/载重';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."vehiclesign" IS '车辆状态标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."vehicletype" IS '车辆类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."vehicleusertype" IS '车辆用户类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."vehiclewidth" IS '车宽';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."verifycode" IS '校验码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."load_time" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."grade_level" IS '分类分级';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."readcipherverify" IS '本次交易读取的EF04加密摘要验证结果';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."tradewritecipher" IS '本次交易生成的EF04加密摘要';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."tradereadcipher" IS '本次交易读取的EF04加密摘要';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_records_01"."cid" IS 'cid';
COMMENT ON TABLE "carmonitdb"."ods_lwzxsfsj_fee_records_01" IS '收费记录表';

-- ----------------------------
-- Table structure for ods_lwzxsfsj_fee_station_enter_01
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01";
CREATE TABLE "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01" (
  "big_id" int8 NOT NULL,
  "cardid" varchar(100) COLLATE "pg_catalog"."default",
  "electricalpercentage" int4,
  "enaxlecount" int4,
  "entime" timestamp(6),
  "entolllanehex" varchar(100) COLLATE "pg_catalog"."default",
  "entolllaneid" varchar(100) COLLATE "pg_catalog"."default",
  "entollstationid" varchar(100) COLLATE "pg_catalog"."default",
  "enweight" numeric(18,2),
  "id" varchar(100) COLLATE "pg_catalog"."default",
  "identifyvehicleid" varchar(100) COLLATE "pg_catalog"."default",
  "lanetype" varchar(100) COLLATE "pg_catalog"."default",
  "mediatype" varchar(100) COLLATE "pg_catalog"."default",
  "operid" varchar(100) COLLATE "pg_catalog"."default",
  "operationmedia" varchar(100) COLLATE "pg_catalog"."default",
  "params" text COLLATE "pg_catalog"."default",
  "passid" varchar(100) COLLATE "pg_catalog"."default",
  "receivetime" timestamp(6),
  "shift" varchar(100) COLLATE "pg_catalog"."default",
  "signstatus" varchar(100) COLLATE "pg_catalog"."default",
  "specialtype" varchar(100) COLLATE "pg_catalog"."default",
  "tac" varchar(100) COLLATE "pg_catalog"."default",
  "terminalno" varchar(100) COLLATE "pg_catalog"."default",
  "terminaltransno" varchar(100) COLLATE "pg_catalog"."default",
  "transfee" numeric(18,2),
  "transtype" varchar(100) COLLATE "pg_catalog"."default",
  "vcount" int4,
  "vehicleclass" varchar(100) COLLATE "pg_catalog"."default",
  "vehicleid" varchar(100) COLLATE "pg_catalog"."default",
  "vehiclesign" varchar(100) COLLATE "pg_catalog"."default",
  "vehiclesignid" varchar(100) COLLATE "pg_catalog"."default",
  "vehicletype" varchar(100) COLLATE "pg_catalog"."default",
  "load_time" timestamp(6),
  "grade_level" varchar(100) COLLATE "pg_catalog"."default",
  "cid" varchar(64) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."cardid" IS 'CPC卡或ETC卡的编号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."electricalpercentage" IS '单片式OBU/CPC卡电量百分比';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."enaxlecount" IS '入站车轴数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."entime" IS '入站时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."entolllanehex" IS '入口车道hex';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."entolllaneid" IS '入口车道id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."entollstationid" IS '入口收费站编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."enweight" IS '入口称重';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."id" IS 'ID';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."identifyvehicleid" IS '车牌号+车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."lanetype" IS '车道类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."mediatype" IS '介质类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."operid" IS '操作id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."operationmedia" IS '作业媒介';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."params" IS '参数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."passid" IS '通行id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."receivetime" IS '接收时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."shift" IS '工班号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."signstatus" IS '标记状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."specialtype" IS '特殊类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."tac" IS 'TAC码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."terminalno" IS '终端机编号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."terminaltransno" IS 'PSAM卡脱机交易序列号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."transfee" IS '交易金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."transtype" IS '交易类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."vcount" IS '总数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."vehicleclass" IS '车种';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."vehicleid" IS '车牌号+车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."vehiclesign" IS '车辆识别标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."vehiclesignid" IS '车牌识别流水号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."vehicletype" IS '车辆类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."load_time" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."grade_level" IS '分类分级';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01"."cid" IS 'cid';
COMMENT ON TABLE "carmonitdb"."ods_lwzxsfsj_fee_station_enter_01" IS '收费站入口数据表';

-- ----------------------------
-- Table structure for ods_lwzxsfsj_fee_station_exit_01
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01";
CREATE TABLE "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01" (
  "big_id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "actualfeeclass" text COLLATE "pg_catalog"."default",
  "axlecount" int2,
  "discountfee" int4,
  "electricalpercentage" int2,
  "enaxlecount" int2,
  "entime" timestamp(6),
  "entolllanehex" text COLLATE "pg_catalog"."default",
  "entolllaneid" text COLLATE "pg_catalog"."default",
  "entollstationid" text COLLATE "pg_catalog"."default",
  "entollstationname" text COLLATE "pg_catalog"."default",
  "envehicleclass" int2,
  "envehicleid" text COLLATE "pg_catalog"."default",
  "envehicletype" int2,
  "enweight" int4,
  "entryoperatorid" text COLLATE "pg_catalog"."default",
  "extime" timestamp(6),
  "extolllaneid" text COLLATE "pg_catalog"."default",
  "extollstationid" text COLLATE "pg_catalog"."default",
  "extollstationname" text COLLATE "pg_catalog"."default",
  "exvehicleclass" int2,
  "exvehicleid" text COLLATE "pg_catalog"."default",
  "exvehicletype" int2,
  "exweight" int4,
  "fee" int4,
  "feeboardplay" text COLLATE "pg_catalog"."default",
  "feemileage" int4,
  "feerate" numeric(10,4),
  "id" text COLLATE "pg_catalog"."default",
  "identification" text COLLATE "pg_catalog"."default",
  "identifyvehicleid" text COLLATE "pg_catalog"."default",
  "lanetype" text COLLATE "pg_catalog"."default",
  "mediano" text COLLATE "pg_catalog"."default",
  "mediatype" text COLLATE "pg_catalog"."default",
  "nocardcount" int2,
  "obuid" text COLLATE "pg_catalog"."default",
  "obusign" text COLLATE "pg_catalog"."default",
  "obutotalamount" int4,
  "obutotaldiscountamount" int4,
  "operid" text COLLATE "pg_catalog"."default",
  "params" text COLLATE "pg_catalog"."default",
  "passid" text COLLATE "pg_catalog"."default",
  "paycardid" text COLLATE "pg_catalog"."default",
  "payfee" int4,
  "paytype" text COLLATE "pg_catalog"."default",
  "provfee" int4,
  "provtranscount" int2,
  "provincecount" int2,
  "receivetime" timestamp(6),
  "shift" text COLLATE "pg_catalog"."default",
  "shortfee" int4,
  "shortfeemileage" int4,
  "signstatus" text COLLATE "pg_catalog"."default",
  "spcrateversion" text COLLATE "pg_catalog"."default",
  "specialtype" text COLLATE "pg_catalog"."default",
  "splitprovince" text COLLATE "pg_catalog"."default",
  "tac" text COLLATE "pg_catalog"."default",
  "terminalno" text COLLATE "pg_catalog"."default",
  "terminaltransno" text COLLATE "pg_catalog"."default",
  "transfee" int4,
  "transpaytype" text COLLATE "pg_catalog"."default",
  "transtype" text COLLATE "pg_catalog"."default",
  "vehiclesign" text COLLATE "pg_catalog"."default",
  "vehiclesignid" text COLLATE "pg_catalog"."default",
  "load_time" timestamp(6),
  "grade_level" text COLLATE "pg_catalog"."default",
  "cid" varchar(64) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."actualfeeclass" IS '实际计费方式';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."axlecount" IS '车轴数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."discountfee" IS '优惠金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."electricalpercentage" IS '单片式OBU/CPC卡电量百分比';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."enaxlecount" IS '入站车轴数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."entime" IS '进站时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."entolllanehex" IS '入口车道hex';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."entolllaneid" IS '进站收费站车道号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."entollstationid" IS '入口收费站编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."entollstationname" IS '入口收费站名称';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."envehicleclass" IS '入口车种';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."envehicleid" IS '入口车牌号+车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."envehicletype" IS '入口车型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."enweight" IS '入口称重';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."entryoperatorid" IS '入口操作人员id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."extime" IS '出站时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."extolllaneid" IS '出口车道号编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."extollstationid" IS '出口收费站编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."extollstationname" IS '出口收费站名称';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."exvehicleclass" IS '出口车种';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."exvehicleid" IS '出口车牌号+车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."exvehicletype" IS '出口车型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."exweight" IS '出口称重';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."fee" IS '费用';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."feeboardplay" IS '费显显示信息';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."feemileage" IS '收费里程';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."feerate" IS '交易金额占比';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."id" IS 'ID';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."identification" IS '开票标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."identifyvehicleid" IS '车牌号+车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."lanetype" IS '车道类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."mediano" IS '介质编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."mediatype" IS '通行介质类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."nocardcount" IS '标签无卡累计次数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."obuid" IS 'OBU序号编码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."obusign" IS 'OBU 单/双片标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."obutotalamount" IS '0BU 总累计交易金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."obutotaldiscountamount" IS 'OBU累计优惠后通行费金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."operid" IS '操作id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."params" IS '参数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."passid" IS '通行id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."paycardid" IS '支付id';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."payfee" IS '应收金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."paytype" IS '支付类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."provtranscount" IS '本省交易成功次数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."provincecount" IS '通行省份个数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."receivetime" IS '接收时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."shift" IS '工班号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."shortfee" IS '最短收费金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."shortfeemileage" IS '最短路径里程数';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."signstatus" IS '标记状态';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."spcrateversion" IS '全网最小费额费率版本号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."specialtype" IS '特殊类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."splitprovince" IS '多条省内交易信息';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."tac" IS 'TAC码';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."terminalno" IS '终端机编号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."terminaltransno" IS 'PSAM卡脱机交易序列号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."transfee" IS '卡面扣费金额';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."transpaytype" IS '交易支付类型';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."transtype" IS '交易类型标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."vehiclesign" IS '车辆状态标识';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."vehiclesignid" IS '车牌识别流水号';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."load_time" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."grade_level" IS '分类分级';
COMMENT ON COLUMN "carmonitdb"."ods_lwzxsfsj_fee_station_exit_01"."cid" IS 'cid';

-- ----------------------------
-- Table structure for ods_rt_szdn_snapshot_flow_202508
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_rt_szdn_snapshot_flow_202508";
CREATE TABLE "carmonitdb"."ods_rt_szdn_snapshot_flow_202508" (
  "big_id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "datasource" varchar(128) COLLATE "pg_catalog"."default",
  "cameratype" varchar(128) COLLATE "pg_catalog"."default",
  "deviceid" varchar(128) COLLATE "pg_catalog"."default",
  "gantrycode" varchar(128) COLLATE "pg_catalog"."default",
  "gantryname" varchar(128) COLLATE "pg_catalog"."default",
  "roadcode" varchar(128) COLLATE "pg_catalog"."default",
  "roadname" varchar(128) COLLATE "pg_catalog"."default",
  "sectioncode" varchar(128) COLLATE "pg_catalog"."default",
  "sectionname" varchar(128) COLLATE "pg_catalog"."default",
  "tollcode" varchar(128) COLLATE "pg_catalog"."default",
  "tollname" varchar(128) COLLATE "pg_catalog"."default",
  "orgcode" varchar(128) COLLATE "pg_catalog"."default",
  "orgname" varchar(128) COLLATE "pg_catalog"."default",
  "hexcode" varchar(128) COLLATE "pg_catalog"."default",
  "direction" int2,
  "pileno" varchar(128) COLLATE "pg_catalog"."default",
  "lon" numeric(9,6),
  "lat" numeric(9,6),
  "deviceip" varchar(128) COLLATE "pg_catalog"."default",
  "siteid" int4,
  "laneid" int2,
  "snapshottimeunix" int8,
  "snapshottime" timestamp(6),
  "receivedtimeunix" int8,
  "receivedtime" timestamp(6),
  "platenumber" varchar(128) COLLATE "pg_catalog"."default",
  "platecolor" varchar(128) COLLATE "pg_catalog"."default",
  "platecolorcode" int2,
  "platetype" varchar(128) COLLATE "pg_catalog"."default",
  "platetypecode" int2,
  "plateconfidence" int2,
  "carbrand" varchar(128) COLLATE "pg_catalog"."default",
  "carcolor" varchar(128) COLLATE "pg_catalog"."default",
  "carcolorcode" int2,
  "cartype" varchar(128) COLLATE "pg_catalog"."default",
  "cartypecode" int2,
  "cardirection" varchar(128) COLLATE "pg_catalog"."default",
  "snappicturepath" text COLLATE "pg_catalog"."default",
  "loadtime" timestamp(6),
  "gradelevel" int2,
  "datauuid" varchar(50) COLLATE "pg_catalog"."default",
  "reserve3" varchar(50) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."datasource" IS '数据类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."cameratype" IS '设备类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."deviceid" IS '设备编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."gantrycode" IS '门架编号（分离）';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."gantryname" IS '门架名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."roadcode" IS '所属路线编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."roadname" IS '所属路线名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."sectioncode" IS '所属路段编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."sectionname" IS '所属路段名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."tollcode" IS '所属收费站编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."tollname" IS '所属收费站名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."orgcode" IS '所属管理中心机构编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."orgname" IS '所属管理中心机构名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."hexcode" IS '门架二进制编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."direction" IS '方向（0: 上行，1: 下行）';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."pileno" IS '桩号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."lon" IS '经度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."lat" IS '纬度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."deviceip" IS '设备IP';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."siteid" IS '站点ID';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."laneid" IS '车道编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."snapshottimeunix" IS '抓拍时间Unix格式';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."receivedtimeunix" IS '接收时间Unix格式';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."receivedtime" IS '接收时间';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."platenumber" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."platecolor" IS '车牌颜色';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."platecolorcode" IS '车牌颜色编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."platetype" IS '车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."platetypecode" IS '车牌类型编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."plateconfidence" IS '车牌置信度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."carbrand" IS '车辆品牌';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."carcolor" IS '车辆颜色';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."carcolorcode" IS '车辆颜色编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."cartype" IS '车辆类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."cartypecode" IS '车辆类型编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."cardirection" IS '行驶方向';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."snappicturepath" IS '图片路径';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."loadtime" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."gradelevel" IS '分类分级';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."datauuid" IS 'uuid';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_202508"."reserve3" IS '备用字段';

-- ----------------------------
-- Table structure for ods_rt_szdn_snapshot_flow_addcode
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode";
CREATE TABLE "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode" (
  "big_id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "datasource" varchar(128) COLLATE "pg_catalog"."default",
  "cameratype" varchar(128) COLLATE "pg_catalog"."default",
  "deviceid" varchar(128) COLLATE "pg_catalog"."default",
  "gantrycode" varchar(128) COLLATE "pg_catalog"."default",
  "gantryname" varchar(128) COLLATE "pg_catalog"."default",
  "roadcode" varchar(128) COLLATE "pg_catalog"."default",
  "roadname" varchar(128) COLLATE "pg_catalog"."default",
  "sectioncode" varchar(128) COLLATE "pg_catalog"."default",
  "sectionname" varchar(128) COLLATE "pg_catalog"."default",
  "tollcode" varchar(128) COLLATE "pg_catalog"."default",
  "tollname" varchar(128) COLLATE "pg_catalog"."default",
  "orgcode" varchar(128) COLLATE "pg_catalog"."default",
  "orgname" varchar(128) COLLATE "pg_catalog"."default",
  "hexcode" varchar(128) COLLATE "pg_catalog"."default",
  "direction" int2,
  "pileno" varchar(128) COLLATE "pg_catalog"."default",
  "lon" numeric(9,6),
  "lat" numeric(9,6),
  "deviceip" varchar(128) COLLATE "pg_catalog"."default",
  "siteid" int4,
  "laneid" int2,
  "snapshottimeunix" int8,
  "snapshottime" timestamp(6),
  "receivedtimeunix" int8,
  "receivedtime" timestamp(6),
  "platenumber" varchar(128) COLLATE "pg_catalog"."default",
  "platecolor" varchar(128) COLLATE "pg_catalog"."default",
  "platecolorcode" int2,
  "platetype" varchar(128) COLLATE "pg_catalog"."default",
  "platetypecode" int2,
  "plateconfidence" int2,
  "carbrand" varchar(128) COLLATE "pg_catalog"."default",
  "carcolor" varchar(128) COLLATE "pg_catalog"."default",
  "carcolorcode" int2,
  "cartype" varchar(128) COLLATE "pg_catalog"."default",
  "cartypecode" int2,
  "cardirection" varchar(128) COLLATE "pg_catalog"."default",
  "snappicturepath" text COLLATE "pg_catalog"."default",
  "loadtime" timestamp(6),
  "gradelevel" int2,
  "datauuid" varchar(50) COLLATE "pg_catalog"."default",
  "reserve3" varchar(50) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."datasource" IS '数据类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."cameratype" IS '设备类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."deviceid" IS '设备编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."gantrycode" IS '门架编号（分离）';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."gantryname" IS '门架名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."roadcode" IS '所属路线编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."roadname" IS '所属路线名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."sectioncode" IS '所属路段编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."sectionname" IS '所属路段名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."tollcode" IS '所属收费站编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."tollname" IS '所属收费站名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."orgcode" IS '所属管理中心机构编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."orgname" IS '所属管理中心机构名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."hexcode" IS '门架二进制编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."direction" IS '方向（0: 上行，1: 下行）';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."pileno" IS '桩号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."lon" IS '经度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."lat" IS '纬度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."deviceip" IS '设备IP';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."siteid" IS '站点ID';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."laneid" IS '车道编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."snapshottimeunix" IS '抓拍时间Unix格式';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."receivedtimeunix" IS '接收时间Unix格式';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."receivedtime" IS '接收时间';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."platenumber" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."platecolor" IS '车牌颜色';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."platecolorcode" IS '车牌颜色编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."platetype" IS '车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."platetypecode" IS '车牌类型编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."plateconfidence" IS '车牌置信度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."carbrand" IS '车辆品牌';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."carcolor" IS '车辆颜色';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."carcolorcode" IS '车辆颜色编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."cartype" IS '车辆类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."cartypecode" IS '车辆类型编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."cardirection" IS '行驶方向';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."snappicturepath" IS '图片路径';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."loadtime" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."gradelevel" IS '分类分级';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."datauuid" IS 'uuid';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_addcode"."reserve3" IS '备用字段';

-- ----------------------------
-- Table structure for ods_rt_szdn_snapshot_flow_provcapture_addcode
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode";
CREATE TABLE "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode" (
  "big_id" int8 NOT NULL,
  "deviceip" varchar(128) COLLATE "pg_catalog"."default",
  "tailcapturetimeunix" int8,
  "tailcapturetime" timestamp(6),
  "extendattribute" text COLLATE "pg_catalog"."default",
  "smallsideimagewidth" int2,
  "axletype" varchar(128) COLLATE "pg_catalog"."default",
  "smallsideimageheight" int2,
  "platecolorcode" int2,
  "platecolor" varchar(128) COLLATE "pg_catalog"."default",
  "cover" varchar(128) COLLATE "pg_catalog"."default",
  "averageauthoritative" int2,
  "headlanecode" int2,
  "specialvehicle" int2,
  "carlength" int2,
  "resulttype" varchar(128) COLLATE "pg_catalog"."default",
  "carhight" int2,
  "carmodelscode" int2,
  "carmodels" varchar(128) COLLATE "pg_catalog"."default",
  "laneposition" varchar(128) COLLATE "pg_catalog"."default",
  "firstauthoritative" int2,
  "tailplateimageheight" int2,
  "axlecount" int2,
  "plateimagewidth" int2,
  "specialclass" varchar(128) COLLATE "pg_catalog"."default",
  "tailplatenumber" varchar(128) COLLATE "pg_catalog"."default",
  "tailimage" varchar(128) COLLATE "pg_catalog"."default",
  "sidecapturetimeunix" int8,
  "sidecapturetime" timestamp(6),
  "sidelanecode" int2,
  "wheelbase" int2,
  "attached" text COLLATE "pg_catalog"."default",
  "wheelcount" int2,
  "guid" varchar(128) COLLATE "pg_catalog"."default",
  "sideimagewidth" int2,
  "plateimageheight" int2,
  "datasource" varchar(128) COLLATE "pg_catalog"."default",
  "carclass" varchar(128) COLLATE "pg_catalog"."default",
  "gantryid" varchar(128) COLLATE "pg_catalog"."default",
  "smallsideimage" varchar(128) COLLATE "pg_catalog"."default",
  "headimageheight" int2,
  "sidescenetypecode" int2,
  "sidescenetype" varchar(128) COLLATE "pg_catalog"."default",
  "tailimagewidth" int2,
  "envstate" varchar(128) COLLATE "pg_catalog"."default",
  "headscenetypecode" int2,
  "headscenetype" varchar(128) COLLATE "pg_catalog"."default",
  "sidedrivingdirectioncode" int2,
  "sidedrivingdirection" varchar(128) COLLATE "pg_catalog"."default",
  "sideimageheight" int2,
  "speed" varchar(128) COLLATE "pg_catalog"."default",
  "tailplateimage" varchar(128) COLLATE "pg_catalog"."default",
  "headdrivingdirectioncode" int2,
  "headdrivingdirection" varchar(128) COLLATE "pg_catalog"."default",
  "cartype" varchar(128) COLLATE "pg_catalog"."default",
  "plateimage" varchar(128) COLLATE "pg_catalog"."default",
  "changelane" varchar(128) COLLATE "pg_catalog"."default",
  "sideimage" varchar(128) COLLATE "pg_catalog"."default",
  "tailplateposition" varchar(128) COLLATE "pg_catalog"."default",
  "headimagewidth" int2,
  "headimage" varchar(128) COLLATE "pg_catalog"."default",
  "carweight" int2,
  "tailimageheight" int2,
  "devicecode" varchar(128) COLLATE "pg_catalog"."default",
  "platenumber" varchar(128) COLLATE "pg_catalog"."default",
  "tailplatecolorcode" int2,
  "tailplatecolor" varchar(128) COLLATE "pg_catalog"."default",
  "uploadtimeunix" int8,
  "uploadtime" timestamp(6),
  "impostoraxlecount" int2,
  "taillanecode" int2,
  "siteid" int2,
  "headcapturetimeunix" int8,
  "headcapturetime" timestamp(6),
  "plateposition" varchar(128) COLLATE "pg_catalog"."default",
  "tailplateimagewidth" int2,
  "loadtime" timestamp(6),
  "gradelevel" int2,
  "datauuid" varchar(50) COLLATE "pg_catalog"."default",
  "reserve1" varchar(50) COLLATE "pg_catalog"."default",
  "reserve2" varchar(50) COLLATE "pg_catalog"."default",
  "reserve3" varchar(50) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."smallsideimageheight" IS '小侧图高度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."platecolorcode" IS '车牌颜色编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."platecolor" IS '车牌颜色';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."cover" IS '遮挡信息';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."averageauthoritative" IS '平均可信度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headlanecode" IS '车头车道号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."specialvehicle" IS '特殊车辆标识';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."carlength" IS '车长';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."resulttype" IS '结果类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."carhight" IS '车高';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."carmodelscode" IS '车型编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."carmodels" IS '车型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."laneposition" IS '车道位置';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."firstauthoritative" IS '首字可信度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailplateimageheight" IS '车尾车牌图高度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."axlecount" IS '车轴数';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."plateimagewidth" IS '车牌图宽度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."specialclass" IS '特殊类别';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailplatenumber" IS '车尾车牌号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailimage" IS '车尾图路径';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sidecapturetimeunix" IS '车身图采集时间(Unix时间戳)';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sidecapturetime" IS '车身图采集时间(可读格式)';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sidelanecode" IS '车身车道号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."wheelbase" IS '轴距';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."attached" IS '附加信息';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."wheelcount" IS '车轮数量';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."guid" IS '全局唯一标识符';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sideimagewidth" IS '车身图宽度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."plateimageheight" IS '车牌图高度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."datasource" IS '数据来源';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."carclass" IS '车辆分类';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."gantryid" IS '门架编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."smallsideimage" IS '小侧图路径';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headimageheight" IS '车头图高度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sidescenetypecode" IS '车侧拍摄场景编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sidescenetype" IS '车侧拍摄场景';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailimagewidth" IS '车尾图宽度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."envstate" IS '环境状态';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headscenetypecode" IS '车头拍摄场景编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headscenetype" IS '车头拍摄场景';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sidedrivingdirectioncode" IS '车侧行驶方向编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sidedrivingdirection" IS '车侧行驶方向';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sideimageheight" IS '车身图高度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."speed" IS '车速';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailplateimage" IS '车尾车牌图路径';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headdrivingdirectioncode" IS '车头行驶方向编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headdrivingdirection" IS '车头行驶方向';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."cartype" IS '车辆类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."plateimage" IS '车牌图路径';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."changelane" IS '变道信息';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."sideimage" IS '车身图路径';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailplateposition" IS '车尾车牌位置';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headimagewidth" IS '车头图宽度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headimage" IS '车头图路径';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."carweight" IS '车重';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailimageheight" IS '车尾图高度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."devicecode" IS '设备编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."platenumber" IS '车牌号码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailplatecolorcode" IS '车尾车牌颜色编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailplatecolor" IS '车尾车牌颜色';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."uploadtimeunix" IS '上传时间(Unix时间戳)';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."uploadtime" IS '上传时间(可读格式)';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."impostoraxlecount" IS '假轴数';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."taillanecode" IS '车尾车道号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."siteid" IS '站点ID';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headcapturetimeunix" IS '车头图采集时间(Unix时间戳)';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."headcapturetime" IS '车头图采集时间(可读格式)';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."plateposition" IS '车牌位置';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode"."tailplateimagewidth" IS '车尾车牌图宽度';
COMMENT ON TABLE "carmonitdb"."ods_rt_szdn_snapshot_flow_provcapture_addcode" IS '省界抓拍';

-- ----------------------------
-- Table structure for ods_rt_szdn_snapshot_flow_stationcapture_addcode
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode";
CREATE TABLE "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode" (
  "big_id" int8 NOT NULL,
  "datasource" varchar(128) COLLATE "pg_catalog"."default",
  "cameratype" varchar(128) COLLATE "pg_catalog"."default",
  "deviceid" varchar(128) COLLATE "pg_catalog"."default",
  "deviceip" varchar(128) COLLATE "pg_catalog"."default",
  "tollcode" varchar(128) COLLATE "pg_catalog"."default",
  "tollname" varchar(128) COLLATE "pg_catalog"."default",
  "orgcode" int8,
  "siteid" int4,
  "laneid" int2,
  "snapshottimeunix" int8,
  "snapshottime" timestamp(6),
  "receivedtimeunix" int8,
  "receivedtime" timestamp(6),
  "platenumber" varchar(128) COLLATE "pg_catalog"."default",
  "platecolorcode" int2,
  "platecolor" varchar(128) COLLATE "pg_catalog"."default",
  "platetypecode" int2,
  "platetype" varchar(128) COLLATE "pg_catalog"."default",
  "plateconfidence" int2,
  "carbrand" varchar(128) COLLATE "pg_catalog"."default",
  "carcolorcode" int2,
  "carcolor" varchar(128) COLLATE "pg_catalog"."default",
  "cartypecode" int2,
  "cartype" varchar(128) COLLATE "pg_catalog"."default",
  "cardirectioncode" int2,
  "cardirection" varchar(128) COLLATE "pg_catalog"."default",
  "snappicturepath" text COLLATE "pg_catalog"."default",
  "loadtime" timestamp(6),
  "gradelevel" int2,
  "datauuid" varchar(50) COLLATE "pg_catalog"."default",
  "maindirection" varchar(50) COLLATE "pg_catalog"."default",
  "maindirectionname" varchar(50) COLLATE "pg_catalog"."default",
  "reserve3" varchar(50) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."datasource" IS '数据类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."cameratype" IS '设备类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."deviceid" IS '设备编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."deviceip" IS '设备IP';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."tollcode" IS '收费站编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."tollname" IS '收费站名称';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."orgcode" IS '组织机构编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."siteid" IS '站点ID';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."laneid" IS '车道编号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."snapshottimeunix" IS '抓拍时间Unix格式';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."snapshottime" IS '抓拍时间';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."receivedtimeunix" IS '接收时间Unix格式';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."receivedtime" IS '接收时间';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."platenumber" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."platecolorcode" IS '车牌颜色编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."platecolor" IS '车牌颜色';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."platetypecode" IS '车牌类型编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."platetype" IS '车牌类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."plateconfidence" IS '车牌置信度';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."carbrand" IS '车辆品牌';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."carcolorcode" IS '车辆颜色编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."carcolor" IS '车辆颜色';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."cartypecode" IS '车辆类型编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."cartype" IS '车辆类型';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."cardirectioncode" IS '行驶方向编码';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."cardirection" IS '行驶方向';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."snappicturepath" IS '图片路径';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."loadtime" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode"."gradelevel" IS '分类分级';
COMMENT ON TABLE "carmonitdb"."ods_rt_szdn_snapshot_flow_stationcapture_addcode" IS '收费站抓拍';

-- ----------------------------
-- Table structure for ods_szdn_gantry
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_szdn_gantry";
CREATE TABLE "carmonitdb"."ods_szdn_gantry" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "gantry_code" text COLLATE "pg_catalog"."default",
  "gantry_name" text COLLATE "pg_catalog"."default",
  "road_code" varchar(40) COLLATE "pg_catalog"."default",
  "section_code" varchar(200) COLLATE "pg_catalog"."default",
  "toll_code" varchar(200) COLLATE "pg_catalog"."default",
  "org_code" text COLLATE "pg_catalog"."default",
  "hex_code" text COLLATE "pg_catalog"."default",
  "direction" varchar(4) COLLATE "pg_catalog"."default",
  "pile_no" varchar(200) COLLATE "pg_catalog"."default",
  "lon" text COLLATE "pg_catalog"."default",
  "lat" text COLLATE "pg_catalog"."default",
  "remark" text COLLATE "pg_catalog"."default",
  "is_virtual" varchar(4) COLLATE "pg_catalog"."default",
  "mileage" text COLLATE "pg_catalog"."default",
  "boundary_gantry_type" varchar(4) COLLATE "pg_catalog"."default",
  "gantry_type" varchar(4) COLLATE "pg_catalog"."default",
  "city_code" text COLLATE "pg_catalog"."default",
  "district_name" text COLLATE "pg_catalog"."default",
  "belong_group" varchar(4) COLLATE "pg_catalog"."default",
  "gantry_code_merge" text COLLATE "pg_catalog"."default",
  "gantry_name_alias" text COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."gantry_code" IS '门架编号（分离）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."gantry_name" IS '门架名称';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."road_code" IS '所属路线编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."section_code" IS '所属路段编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."toll_code" IS '所属收费站编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."org_code" IS '所属管理中心机构编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."hex_code" IS '门架二进制编号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."direction" IS '方向（0: 上行，1: 下行）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."pile_no" IS '桩号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."lon" IS '经度';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."lat" IS '纬度';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."is_virtual" IS '是否虚门架（0：否，1：是）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."mileage" IS '里程';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."boundary_gantry_type" IS '边界门架类型（0：边界入口门架，1：边界出口门架）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."gantry_type" IS '门架类型（0：收费门架，1：交调门架）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."city_code" IS '城市编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."district_name" IS '行政区名称';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."belong_group" IS '是否属于集团，0：否；1：是';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."gantry_code_merge" IS '门架编号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry"."gantry_name_alias" IS '门架别名';
COMMENT ON TABLE "carmonitdb"."ods_szdn_gantry" IS '门架信息表';

-- ----------------------------
-- Table structure for ods_szdn_gantry_ip
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_szdn_gantry_ip";
CREATE TABLE "carmonitdb"."ods_szdn_gantry_ip" (
  "id" int8 NOT NULL,
  "gantry_code" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "gantry_name" varchar(128) COLLATE "pg_catalog"."default" NOT NULL,
  "org_code" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "ip" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "brand" varchar(64) COLLATE "pg_catalog"."default",
  "type" varchar(10) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry_ip"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry_ip"."gantry_code" IS '门架编号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry_ip"."gantry_name" IS '门架名称';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry_ip"."org_code" IS '机构编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry_ip"."ip" IS '设备ip';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_gantry_ip"."type" IS '类型1是省界门架';
COMMENT ON TABLE "carmonitdb"."ods_szdn_gantry_ip" IS '省界设备ip表';

-- ----------------------------
-- Table structure for ods_szdn_province_border_vehicle_weight_newstructure
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure";
CREATE TABLE "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure" (
  "dataSource" varchar(50) COLLATE "pg_catalog"."default",
  "dataType" varchar(10) COLLATE "pg_catalog"."default",
  "plateNo" varchar(30) COLLATE "pg_catalog"."default",
  "siteId" text COLLATE "pg_catalog"."default",
  "location" varchar(50) COLLATE "pg_catalog"."default",
  "driveNo" int4,
  "plateColor" varchar(20) COLLATE "pg_catalog"."default",
  "plateColorCode" varchar(20) COLLATE "pg_catalog"."default",
  "plateType" varchar(20) COLLATE "pg_catalog"."default",
  "plateTypeCode" varchar(20) COLLATE "pg_catalog"."default",
  "vehicleColor" varchar(20) COLLATE "pg_catalog"."default",
  "vehicleColorCode" varchar(20) COLLATE "pg_catalog"."default",
  "vehicleType" varchar(20) COLLATE "pg_catalog"."default",
  "vehicleTypeCode" varchar(20) COLLATE "pg_catalog"."default",
  "vehicleSpeed" int4,
  "isOverweight" int4,
  "axleNum" int4,
  "overWeight" int4,
  "vehicleWeight" int4,
  "limitWeight" int4,
  "checkTimeUnix" int8,
  "checkTime" timestamp(6),
  "axleModel" int4,
  "loadRate" float8,
  "axleArray" text COLLATE "pg_catalog"."default",
  "weighingImagesArry" text COLLATE "pg_catalog"."default",
  "load_time" timestamp(6),
  "grade_level" int4,
  "datauuid" varchar(50) COLLATE "pg_catalog"."default",
  "reserve1" varchar(50) COLLATE "pg_catalog"."default",
  "reserve2" varchar(50) COLLATE "pg_catalog"."default",
  "reserve3" varchar(50) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."dataSource" IS '数据来源';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."dataType" IS '数据类型';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."plateNo" IS '车牌号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."siteId" IS '站点ID';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."location" IS '设备地点';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."driveNo" IS '车道号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."plateColor" IS '车牌颜色索引';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."plateColorCode" IS '车牌颜色代码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."plateType" IS '车牌类型索引';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."plateTypeCode" IS '车牌类型代码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."vehicleColor" IS '车辆颜色代号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."vehicleColorCode" IS '车辆颜色代码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."vehicleType" IS '车辆类型代号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."vehicleTypeCode" IS '车辆类型代码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."vehicleSpeed" IS '车辆速度（km/h）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."isOverweight" IS '是否超载';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."axleNum" IS '轴数';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."overWeight" IS '超重量（KG）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."vehicleWeight" IS '重量（KG）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."limitWeight" IS '车辆限重（KG）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."checkTimeUnix" IS '检测时间Unix格式';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."checkTime" IS '检测时间';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."axleModel" IS '轴型';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."loadRate" IS '超载率';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."axleArray" IS '轴型详细数据';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."weighingImagesArry" IS '图片数组';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."load_time" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."grade_level" IS '分类分级';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure"."datauuid" IS 'datauuid';
COMMENT ON TABLE "carmonitdb"."ods_szdn_province_border_vehicle_weight_newstructure" IS '省界称重';

-- ----------------------------
-- Table structure for ods_szdn_section
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_szdn_section";
CREATE TABLE "carmonitdb"."ods_szdn_section" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "road_code" text COLLATE "pg_catalog"."default",
  "road_name" text COLLATE "pg_catalog"."default",
  "section_code" text COLLATE "pg_catalog"."default",
  "section_name" text COLLATE "pg_catalog"."default",
  "start_pile_no" float8,
  "end_pile_no" float8,
  "org_code" varchar(200) COLLATE "pg_catalog"."default",
  "org_name" text COLLATE "pg_catalog"."default",
  "org_level_code" varchar(200) COLLATE "pg_catalog"."default",
  "org_category" varchar(200) COLLATE "pg_catalog"."default",
  "mileage" float8,
  "open_date" timestamp(6)
)
;
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."road_code" IS '路线编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."road_name" IS '路线名称';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."section_code" IS '路段编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."section_name" IS '路段名称';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."start_pile_no" IS '起点桩号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."end_pile_no" IS '终点桩号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."org_code" IS '机构代码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."org_name" IS '机构名称';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."org_level_code" IS '层级代码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."org_category" IS '机构分类';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."mileage" IS '里程';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_section"."open_date" IS '通车日期';
COMMENT ON TABLE "carmonitdb"."ods_szdn_section" IS '路段信息表';

-- ----------------------------
-- Table structure for ods_szdn_toll
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_szdn_toll";
CREATE TABLE "carmonitdb"."ods_szdn_toll" (
  "id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "road_code" varchar(40) COLLATE "pg_catalog"."default",
  "id_card" text COLLATE "pg_catalog"."default",
  "toll_code" varchar(200) COLLATE "pg_catalog"."default",
  "toll_name" text COLLATE "pg_catalog"."default",
  "pile_no" varchar(200) COLLATE "pg_catalog"."default",
  "org_name" text COLLATE "pg_catalog"."default",
  "hex_code" varchar(200) COLLATE "pg_catalog"."default",
  "state_code" varchar(200) COLLATE "pg_catalog"."default",
  "org_code" text COLLATE "pg_catalog"."default",
  "longitude" varchar(200) COLLATE "pg_catalog"."default",
  "latitude" varchar(200) COLLATE "pg_catalog"."default",
  "open_date" timestamp(6),
  "toll_alias_name" text COLLATE "pg_catalog"."default",
  "in_monitor_resource" text COLLATE "pg_catalog"."default",
  "lane_monitor_resource" text COLLATE "pg_catalog"."default",
  "square_monitor_resource" text COLLATE "pg_catalog"."default",
  "dynamic_monitor_resource" text COLLATE "pg_catalog"."default",
  "toll_code_merge" varchar(200) COLLATE "pg_catalog"."default",
  "state_code_merge" varchar(200) COLLATE "pg_catalog"."default",
  "toll_name_merge" text COLLATE "pg_catalog"."default",
  "section_code" text COLLATE "pg_catalog"."default",
  "toll_org_code" varchar(200) COLLATE "pg_catalog"."default",
  "is_access" char(1) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."id" IS '主键';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."road_code" IS '路线编号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."id_card" IS '收费站业务唯一编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."toll_code" IS '收费站编号（内部）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."toll_name" IS '收费站名称（内部）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."pile_no" IS '桩号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."org_name" IS '所属机构名称';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."hex_code" IS '收费站HEX编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."state_code" IS '国网编号（内部）';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."org_code" IS '机构编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."longitude" IS '经度';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."latitude" IS '纬度';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."open_date" IS '开通日期';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."toll_alias_name" IS '收费站别名';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."in_monitor_resource" IS '入口治超监控资源，多个以英文逗号分割';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."lane_monitor_resource" IS '车道抓拍监控资源，多个以英文逗号分割';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."square_monitor_resource" IS '广场监控资源，多个以英文逗号分割';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."dynamic_monitor_resource" IS '动环监控资源，多个以英文逗号分割';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."toll_code_merge" IS '收费站编号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."state_code_merge" IS '国网编号';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."toll_name_merge" IS '收费站名称';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."section_code" IS '所属路段编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."toll_org_code" IS '收费站对应机构编码';
COMMENT ON COLUMN "carmonitdb"."ods_szdn_toll"."is_access" IS '流水是否接入';
COMMENT ON TABLE "carmonitdb"."ods_szdn_toll" IS '收费站基础信息';

-- ----------------------------
-- Table structure for ods_szdn_toll_station_ip
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_szdn_toll_station_ip";
CREATE TABLE "carmonitdb"."ods_szdn_toll_station_ip" (
  "id" int8 NOT NULL,
  "toll_code" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "toll_name" varchar(128) COLLATE "pg_catalog"."default" NOT NULL,
  "org_code" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "ip" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "brand" varchar(64) COLLATE "pg_catalog"."default"
)
;
COMMENT ON TABLE "carmonitdb"."ods_szdn_toll_station_ip" IS '收费站ip表';

-- ----------------------------
-- Table structure for ods_yhgl_v_base_org
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."ods_yhgl_v_base_org";
CREATE TABLE "carmonitdb"."ods_yhgl_v_base_org" (
  "big_id" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "org_code" text COLLATE "pg_catalog"."default" NOT NULL,
  "org_name" text COLLATE "pg_catalog"."default",
  "org_short_name" text COLLATE "pg_catalog"."default",
  "org_parent_id" varchar(128) COLLATE "pg_catalog"."default",
  "org_level_code" text COLLATE "pg_catalog"."default",
  "org_is_virtual" varchar(80) COLLATE "pg_catalog"."default",
  "org_maintenance" varchar(200) COLLATE "pg_catalog"."default",
  "org_sequence" int4,
  "org_is_manager" varchar(200) COLLATE "pg_catalog"."default",
  "org_is_deleted" varchar(80) COLLATE "pg_catalog"."default",
  "org_category" varchar(80) COLLATE "pg_catalog"."default",
  "org_is_authorized" varchar(80) COLLATE "pg_catalog"."default",
  "org_address" text COLLATE "pg_catalog"."default",
  "org_is_yh_autarky" varchar(200) COLLATE "pg_catalog"."default",
  "load_time" timestamp(6),
  "grade_level" int2
)
;
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_code" IS '机构代码';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_name" IS '机构名称';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_short_name" IS '机构简称';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_parent_id" IS '上级机构ID';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_level_code" IS '层级代码';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_is_virtual" IS '是否虚机构1：虚机构，0：非需机构';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_maintenance" IS '是否是养护类（1：是，0否）';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_sequence" IS '机构顺序';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_is_manager" IS '是否管理单位，主要指是否是路段管理单位(1：是,0：否)';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_is_deleted" IS '是否删除1：是0：否';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_category" IS '机构分类01	集团02公司03管理中心10部门11所12服务区13养护区14站15项目办16信息中心17项目部99其它';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_is_authorized" IS '是否授权机构1：是0：否';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_address" IS '机构地址';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."org_is_yh_autarky" IS '是自营养护单位';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."load_time" IS '加载时间';
COMMENT ON COLUMN "carmonitdb"."ods_yhgl_v_base_org"."grade_level" IS '分类分级';
COMMENT ON TABLE "carmonitdb"."ods_yhgl_v_base_org" IS '机构信息';

-- ----------------------------
-- Table structure for qrtz_blob_triggers
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_blob_triggers";
CREATE TABLE "carmonitdb"."qrtz_blob_triggers" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_group" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "blob_data" bytea
)
;

-- ----------------------------
-- Table structure for qrtz_calendars
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_calendars";
CREATE TABLE "carmonitdb"."qrtz_calendars" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "calendar_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "calendar" bytea NOT NULL
)
;

-- ----------------------------
-- Table structure for qrtz_cron_triggers
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_cron_triggers";
CREATE TABLE "carmonitdb"."qrtz_cron_triggers" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_group" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "cron_expression" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "time_zone_id" varchar(80) COLLATE "pg_catalog"."default"
)
;

-- ----------------------------
-- Table structure for qrtz_fired_triggers
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_fired_triggers";
CREATE TABLE "carmonitdb"."qrtz_fired_triggers" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "entry_id" varchar(95) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_group" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "instance_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "fired_time" int8 NOT NULL,
  "sched_time" int8 NOT NULL,
  "priority" int4 NOT NULL,
  "state" varchar(16) COLLATE "pg_catalog"."default" NOT NULL,
  "job_name" varchar(200) COLLATE "pg_catalog"."default",
  "job_group" varchar(200) COLLATE "pg_catalog"."default",
  "is_nonconcurrent" varchar(1) COLLATE "pg_catalog"."default",
  "requests_recovery" varchar(1) COLLATE "pg_catalog"."default"
)
;

-- ----------------------------
-- Table structure for qrtz_job_details
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_job_details";
CREATE TABLE "carmonitdb"."qrtz_job_details" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "job_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "job_group" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "description" varchar(250) COLLATE "pg_catalog"."default",
  "job_class_name" varchar(250) COLLATE "pg_catalog"."default" NOT NULL,
  "is_durable" varchar(1) COLLATE "pg_catalog"."default" NOT NULL,
  "is_nonconcurrent" varchar(1) COLLATE "pg_catalog"."default" NOT NULL,
  "is_update_data" varchar(1) COLLATE "pg_catalog"."default" NOT NULL,
  "requests_recovery" varchar(1) COLLATE "pg_catalog"."default" NOT NULL,
  "job_data" bytea
)
;

-- ----------------------------
-- Table structure for qrtz_locks
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_locks";
CREATE TABLE "carmonitdb"."qrtz_locks" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "lock_name" varchar(40) COLLATE "pg_catalog"."default" NOT NULL
)
;

-- ----------------------------
-- Table structure for qrtz_paused_trigger_grps
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_paused_trigger_grps";
CREATE TABLE "carmonitdb"."qrtz_paused_trigger_grps" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_group" varchar(200) COLLATE "pg_catalog"."default" NOT NULL
)
;

-- ----------------------------
-- Table structure for qrtz_scheduler_state
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_scheduler_state";
CREATE TABLE "carmonitdb"."qrtz_scheduler_state" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "instance_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "last_checkin_time" int8 NOT NULL,
  "checkin_interval" int8 NOT NULL
)
;

-- ----------------------------
-- Table structure for qrtz_simple_triggers
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_simple_triggers";
CREATE TABLE "carmonitdb"."qrtz_simple_triggers" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_group" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "repeat_count" int8 NOT NULL,
  "repeat_interval" int8 NOT NULL,
  "times_triggered" int8 NOT NULL
)
;

-- ----------------------------
-- Table structure for qrtz_simprop_triggers
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_simprop_triggers";
CREATE TABLE "carmonitdb"."qrtz_simprop_triggers" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_group" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "str_prop_1" varchar(512) COLLATE "pg_catalog"."default",
  "str_prop_2" varchar(512) COLLATE "pg_catalog"."default",
  "str_prop_3" varchar(512) COLLATE "pg_catalog"."default",
  "int_prop_1" int4,
  "int_prop_2" int4,
  "long_prop_1" int8,
  "long_prop_2" int8,
  "dec_prop_1" numeric(13,4),
  "dec_prop_2" numeric(13,4),
  "bool_prop_1" varchar(1) COLLATE "pg_catalog"."default",
  "bool_prop_2" varchar(1) COLLATE "pg_catalog"."default"
)
;

-- ----------------------------
-- Table structure for qrtz_triggers
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."qrtz_triggers";
CREATE TABLE "carmonitdb"."qrtz_triggers" (
  "sched_name" varchar(120) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_group" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "job_name" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "job_group" varchar(200) COLLATE "pg_catalog"."default" NOT NULL,
  "description" varchar(250) COLLATE "pg_catalog"."default",
  "next_fire_time" int8,
  "prev_fire_time" int8,
  "priority" int4,
  "trigger_state" varchar(16) COLLATE "pg_catalog"."default" NOT NULL,
  "trigger_type" varchar(8) COLLATE "pg_catalog"."default" NOT NULL,
  "start_time" int8 NOT NULL,
  "end_time" int8,
  "calendar_name" varchar(200) COLLATE "pg_catalog"."default",
  "misfire_instr" int2,
  "job_data" bytea
)
;

-- ----------------------------
-- Table structure for sys_config
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_config";
CREATE TABLE "carmonitdb"."sys_config" (
  "config_id" int4 NOT NULL,
  "config_name" varchar(100) COLLATE "pg_catalog"."default",
  "config_key" varchar(100) COLLATE "pg_catalog"."default",
  "config_value" varchar(500) COLLATE "pg_catalog"."default",
  "config_type" char(1) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "remark" varchar(500) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."sys_config"."config_id" IS '参数主键';
COMMENT ON COLUMN "carmonitdb"."sys_config"."config_name" IS '参数名称';
COMMENT ON COLUMN "carmonitdb"."sys_config"."config_key" IS '参数键名';
COMMENT ON COLUMN "carmonitdb"."sys_config"."config_value" IS '参数键值';
COMMENT ON COLUMN "carmonitdb"."sys_config"."config_type" IS '系统内置（Y是 N否）';
COMMENT ON COLUMN "carmonitdb"."sys_config"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_config"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_config"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_config"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_config"."remark" IS '备注';
COMMENT ON TABLE "carmonitdb"."sys_config" IS '参数配置表';

-- ----------------------------
-- Table structure for sys_dept
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_dept";
CREATE TABLE "carmonitdb"."sys_dept" (
  "dept_id" int8 NOT NULL,
  "parent_id" int8,
  "ancestors" varchar(50) COLLATE "pg_catalog"."default",
  "dept_name" varchar(30) COLLATE "pg_catalog"."default",
  "order_num" int4,
  "leader_id" int8,
  "leader" varchar(100) COLLATE "pg_catalog"."default",
  "fgld_id" int8,
  "fgld_name" varchar(100) COLLATE "pg_catalog"."default",
  "bank_name" varchar(100) COLLATE "pg_catalog"."default",
  "account" varchar(100) COLLATE "pg_catalog"."default",
  "social_code" varchar(100) COLLATE "pg_catalog"."default",
  "postal_code" varchar(100) COLLATE "pg_catalog"."default",
  "address" varchar(200) COLLATE "pg_catalog"."default",
  "phone" varchar(11) COLLATE "pg_catalog"."default",
  "email" varchar(50) COLLATE "pg_catalog"."default",
  "status" char(1) COLLATE "pg_catalog"."default",
  "is_zbzg" char(1) COLLATE "pg_catalog"."default",
  "is_uint" char(1) COLLATE "pg_catalog"."default",
  "tree_leavel" int4,
  "sub_code" varchar(500) COLLATE "pg_catalog"."default",
  "dept_jc" varchar(50) COLLATE "pg_catalog"."default",
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."sys_dept"."dept_id" IS '部门id';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."parent_id" IS '父部门id';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."ancestors" IS '祖级列表';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."dept_name" IS '部门名称';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."order_num" IS '显示顺序';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."leader_id" IS '负责人id';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."leader" IS '负责人';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."fgld_id" IS '分管领导id';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."fgld_name" IS '分管领导名称';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."bank_name" IS '开户行';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."account" IS '账号';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."social_code" IS '部门编码';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."postal_code" IS '父编码';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."address" IS '通讯地址';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."phone" IS '联系电话';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."email" IS '邮箱';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."status" IS '部门状态（0正常 1停用）';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."is_zbzg" IS '是否有招标资格(0否1是)';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."is_uint" IS '是否是单位(0否1是)';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."tree_leavel" IS '树级别';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."sub_code" IS '树编号';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."dept_jc" IS '简称';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."del_flag" IS '删除标志（0代表存在 2代表删除）';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_dept"."tenant_id" IS '租户单位id';
COMMENT ON TABLE "carmonitdb"."sys_dept" IS '部门表';

-- ----------------------------
-- Table structure for sys_dict_data
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_dict_data";
CREATE TABLE "carmonitdb"."sys_dict_data" (
  "dict_code" int8 NOT NULL,
  "dict_sort" int4,
  "dict_label" varchar(100) COLLATE "pg_catalog"."default",
  "dict_value" varchar(100) COLLATE "pg_catalog"."default",
  "dict_type" varchar(100) COLLATE "pg_catalog"."default",
  "css_class" varchar(100) COLLATE "pg_catalog"."default",
  "list_class" varchar(100) COLLATE "pg_catalog"."default",
  "is_default" char(1) COLLATE "pg_catalog"."default",
  "status" char(1) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "remark" varchar(500) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."dict_code" IS '字典编码';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."dict_sort" IS '字典排序';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."dict_label" IS '字典标签';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."dict_value" IS '字典键值';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."dict_type" IS '字典类型';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."css_class" IS '样式属性（其他样式扩展）';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."list_class" IS '表格回显样式';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."is_default" IS '是否默认（Y是 N否）';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."status" IS '状态（0正常 1停用）';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_dict_data"."remark" IS '备注';
COMMENT ON TABLE "carmonitdb"."sys_dict_data" IS '字典数据表';

-- ----------------------------
-- Table structure for sys_dict_type
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_dict_type";
CREATE TABLE "carmonitdb"."sys_dict_type" (
  "dict_id" int8 NOT NULL,
  "dict_name" varchar(100) COLLATE "pg_catalog"."default",
  "dict_type" varchar(100) COLLATE "pg_catalog"."default",
  "status" char(1) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "remark" varchar(500) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."sys_dict_type"."dict_id" IS '字典主键';
COMMENT ON COLUMN "carmonitdb"."sys_dict_type"."dict_name" IS '字典名称';
COMMENT ON COLUMN "carmonitdb"."sys_dict_type"."dict_type" IS '字典类型';
COMMENT ON COLUMN "carmonitdb"."sys_dict_type"."status" IS '状态（0正常 1停用）';
COMMENT ON COLUMN "carmonitdb"."sys_dict_type"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_dict_type"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_dict_type"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_dict_type"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_dict_type"."remark" IS '备注';
COMMENT ON TABLE "carmonitdb"."sys_dict_type" IS '字典类型表';

-- ----------------------------
-- Table structure for sys_file
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_file";
CREATE TABLE "carmonitdb"."sys_file" (
  "id" int8 NOT NULL,
  "file_name" varchar(200) COLLATE "pg_catalog"."default",
  "bucket_name" varchar(200) COLLATE "pg_catalog"."default",
  "original" varchar(256) COLLATE "pg_catalog"."default",
  "type" varchar(50) COLLATE "pg_catalog"."default",
  "file_size" int8,
  "buss_type" varchar(50) COLLATE "pg_catalog"."default",
  "buss_name" varchar(50) COLLATE "pg_catalog"."default",
  "create_user" varchar(32) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_user" varchar(32) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."sys_file"."id" IS '编号';
COMMENT ON COLUMN "carmonitdb"."sys_file"."file_name" IS '文件名称';
COMMENT ON COLUMN "carmonitdb"."sys_file"."bucket_name" IS '上传包名';
COMMENT ON COLUMN "carmonitdb"."sys_file"."original" IS '上传文件名称';
COMMENT ON COLUMN "carmonitdb"."sys_file"."type" IS '文件类型';
COMMENT ON COLUMN "carmonitdb"."sys_file"."file_size" IS '文件大小';
COMMENT ON COLUMN "carmonitdb"."sys_file"."buss_type" IS '业务类型';
COMMENT ON COLUMN "carmonitdb"."sys_file"."buss_name" IS '业务名称';
COMMENT ON COLUMN "carmonitdb"."sys_file"."create_time" IS '上传时间';
COMMENT ON COLUMN "carmonitdb"."sys_file"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_file"."tenant_id" IS '所属租户';
COMMENT ON TABLE "carmonitdb"."sys_file" IS '文件管理表';

-- ----------------------------
-- Table structure for sys_index_menu
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_index_menu";
CREATE TABLE "carmonitdb"."sys_index_menu" (
  "ID" int8 NOT NULL,
  "USER_ID" int8,
  "MENU_ID" int8,
  "SORT" int4,
  "EPS_ID" int8,
  "DEL_FLAG" char(1) COLLATE "pg_catalog"."default",
  "CREATE_BY" int8,
  "CREATE_TIME" timestamp(6),
  "UPDATE_BY" int8,
  "UPDATE_TIME" timestamp(6),
  "TENANT_ID" int8
)
;
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."ID" IS '主键';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."USER_ID" IS '用户ID';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."MENU_ID" IS '菜单ID';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."SORT" IS '排序';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."EPS_ID" IS '创建人所在单位或科室';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."DEL_FLAG" IS '删除标志（0存在 1删除）';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."CREATE_BY" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."CREATE_TIME" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."UPDATE_BY" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."UPDATE_TIME" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_index_menu"."TENANT_ID" IS '租户单位ID';
COMMENT ON TABLE "carmonitdb"."sys_index_menu" IS '用户常用菜单';

-- ----------------------------
-- Table structure for sys_job
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_job";
CREATE TABLE "carmonitdb"."sys_job" (
  "job_id" int8 NOT NULL,
  "job_name" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "job_group" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "invoke_target" varchar(500) COLLATE "pg_catalog"."default" NOT NULL,
  "cron_expression" varchar(255) COLLATE "pg_catalog"."default",
  "misfire_policy" varchar(20) COLLATE "pg_catalog"."default",
  "concurrent" char(1) COLLATE "pg_catalog"."default",
  "status" char(1) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "remark" varchar(500) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."sys_job"."job_id" IS '任务ID';
COMMENT ON COLUMN "carmonitdb"."sys_job"."job_name" IS '任务名称';
COMMENT ON COLUMN "carmonitdb"."sys_job"."job_group" IS '任务组名';
COMMENT ON COLUMN "carmonitdb"."sys_job"."invoke_target" IS '调用目标字符串';
COMMENT ON COLUMN "carmonitdb"."sys_job"."cron_expression" IS 'cron执行表达式';
COMMENT ON COLUMN "carmonitdb"."sys_job"."misfire_policy" IS '计划执行错误策略（1立即执行 2执行一次 3放弃执行）';
COMMENT ON COLUMN "carmonitdb"."sys_job"."concurrent" IS '是否并发执行（0允许 1禁止）';
COMMENT ON COLUMN "carmonitdb"."sys_job"."status" IS '状态（0正常 1暂停）';
COMMENT ON COLUMN "carmonitdb"."sys_job"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_job"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_job"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_job"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_job"."remark" IS '备注信息';
COMMENT ON TABLE "carmonitdb"."sys_job" IS '定时任务调度表';

-- ----------------------------
-- Table structure for sys_job_log
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_job_log";
CREATE TABLE "carmonitdb"."sys_job_log" (
  "job_log_id" int8 NOT NULL,
  "job_name" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "job_group" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "invoke_target" varchar(500) COLLATE "pg_catalog"."default" NOT NULL,
  "job_message" varchar(500) COLLATE "pg_catalog"."default",
  "status" char(1) COLLATE "pg_catalog"."default",
  "exception_info" varchar(2000) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6)
)
;
COMMENT ON COLUMN "carmonitdb"."sys_job_log"."job_log_id" IS '任务日志ID';
COMMENT ON COLUMN "carmonitdb"."sys_job_log"."job_name" IS '任务名称';
COMMENT ON COLUMN "carmonitdb"."sys_job_log"."job_group" IS '任务组名';
COMMENT ON COLUMN "carmonitdb"."sys_job_log"."invoke_target" IS '调用目标字符串';
COMMENT ON COLUMN "carmonitdb"."sys_job_log"."job_message" IS '日志信息';
COMMENT ON COLUMN "carmonitdb"."sys_job_log"."status" IS '执行状态（0正常 1失败）';
COMMENT ON COLUMN "carmonitdb"."sys_job_log"."exception_info" IS '异常信息';
COMMENT ON COLUMN "carmonitdb"."sys_job_log"."create_time" IS '创建时间';
COMMENT ON TABLE "carmonitdb"."sys_job_log" IS '定时任务调度日志表';

-- ----------------------------
-- Table structure for sys_logininfor
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_logininfor";
CREATE TABLE "carmonitdb"."sys_logininfor" (
  "info_id" int8 NOT NULL,
  "user_name" varchar(50) COLLATE "pg_catalog"."default",
  "ipaddr" varchar(128) COLLATE "pg_catalog"."default",
  "login_location" varchar(255) COLLATE "pg_catalog"."default",
  "browser" varchar(50) COLLATE "pg_catalog"."default",
  "os" varchar(50) COLLATE "pg_catalog"."default",
  "status" char(1) COLLATE "pg_catalog"."default",
  "msg" varchar(255) COLLATE "pg_catalog"."default",
  "login_time" timestamp(6)
)
;
COMMENT ON COLUMN "carmonitdb"."sys_logininfor"."info_id" IS '访问ID';
COMMENT ON COLUMN "carmonitdb"."sys_logininfor"."user_name" IS '用户账号';
COMMENT ON COLUMN "carmonitdb"."sys_logininfor"."ipaddr" IS '登录IP地址';
COMMENT ON COLUMN "carmonitdb"."sys_logininfor"."login_location" IS '登录地点';
COMMENT ON COLUMN "carmonitdb"."sys_logininfor"."browser" IS '浏览器类型';
COMMENT ON COLUMN "carmonitdb"."sys_logininfor"."os" IS '操作系统';
COMMENT ON COLUMN "carmonitdb"."sys_logininfor"."status" IS '登录状态（0成功 1失败）';
COMMENT ON COLUMN "carmonitdb"."sys_logininfor"."msg" IS '提示消息';
COMMENT ON COLUMN "carmonitdb"."sys_logininfor"."login_time" IS '访问时间';
COMMENT ON TABLE "carmonitdb"."sys_logininfor" IS '系统访问记录';

-- ----------------------------
-- Table structure for sys_menu
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_menu";
CREATE TABLE "carmonitdb"."sys_menu" (
  "menu_id" int8 NOT NULL,
  "menu_name" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "parent_id" int8,
  "order_num" int4,
  "path" varchar(200) COLLATE "pg_catalog"."default",
  "component" varchar(255) COLLATE "pg_catalog"."default",
  "is_frame" int4,
  "is_cache" int4,
  "menu_type" char(1) COLLATE "pg_catalog"."default",
  "visible" char(1) COLLATE "pg_catalog"."default",
  "status" char(1) COLLATE "pg_catalog"."default",
  "perms" varchar(100) COLLATE "pg_catalog"."default",
  "icon" varchar(100) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "remark" varchar(500) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."sys_menu"."menu_id" IS '菜单ID';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."menu_name" IS '菜单名称';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."parent_id" IS '父菜单ID';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."order_num" IS '显示顺序';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."path" IS '路由地址';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."component" IS '组件路径';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."is_frame" IS '是否为外链（0是 1否）';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."is_cache" IS '是否缓存（0缓存 1不缓存）';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."menu_type" IS '菜单类型（M目录 C菜单 F按钮）';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."visible" IS '菜单状态（0显示 1隐藏）';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."status" IS '菜单状态（0正常 1停用）';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."perms" IS '权限标识';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."icon" IS '菜单图标';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_menu"."remark" IS '备注';
COMMENT ON TABLE "carmonitdb"."sys_menu" IS '菜单权限表';

-- ----------------------------
-- Table structure for sys_notice
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_notice";
CREATE TABLE "carmonitdb"."sys_notice" (
  "notice_id" int4 NOT NULL,
  "notice_title" varchar(400) COLLATE "pg_catalog"."default",
  "notice_type" char(1) COLLATE "pg_catalog"."default" NOT NULL,
  "notice_content" bytea,
  "status" char(1) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "remark" varchar(255) COLLATE "pg_catalog"."default",
  "buss_id" varchar(50) COLLATE "pg_catalog"."default",
  "buss_name" varchar(200) COLLATE "pg_catalog"."default",
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."sys_notice"."notice_id" IS '公告ID';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."notice_type" IS '公告类型（1通知 2公告）';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."notice_content" IS '公告内容';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."status" IS '公告状态（0正常 1关闭）';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."buss_id" IS '业务id';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."buss_name" IS '业务名称';
COMMENT ON COLUMN "carmonitdb"."sys_notice"."tenant_id" IS '业务id';
COMMENT ON TABLE "carmonitdb"."sys_notice" IS '通知公告表';

-- ----------------------------
-- Table structure for sys_oper_log
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_oper_log";
CREATE TABLE "carmonitdb"."sys_oper_log" (
  "oper_id" int8 NOT NULL,
  "title" varchar(50) COLLATE "pg_catalog"."default",
  "business_type" int4,
  "method" varchar(100) COLLATE "pg_catalog"."default",
  "request_method" varchar(10) COLLATE "pg_catalog"."default",
  "operator_type" int4,
  "oper_name" varchar(50) COLLATE "pg_catalog"."default",
  "dept_name" varchar(50) COLLATE "pg_catalog"."default",
  "oper_url" varchar(255) COLLATE "pg_catalog"."default",
  "oper_ip" varchar(128) COLLATE "pg_catalog"."default",
  "oper_location" varchar(255) COLLATE "pg_catalog"."default",
  "oper_param" text COLLATE "pg_catalog"."default",
  "json_result" text COLLATE "pg_catalog"."default",
  "status" int4,
  "error_msg" varchar(2000) COLLATE "pg_catalog"."default",
  "oper_time" timestamp(6)
)
;
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."oper_id" IS '日志主键';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."title" IS '模块标题';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."business_type" IS '业务类型（0其它 1新增 2修改 3删除）';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."method" IS '方法名称';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."request_method" IS '请求方式';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."operator_type" IS '操作类别（0其它 1后台用户 2手机端用户）';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."oper_name" IS '操作人员';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."dept_name" IS '部门名称';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."oper_url" IS '请求URL';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."oper_ip" IS '主机地址';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."oper_location" IS '操作地点';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."oper_param" IS '请求参数';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."json_result" IS '返回参数';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."status" IS '操作状态（0正常 1异常）';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."error_msg" IS '错误消息';
COMMENT ON COLUMN "carmonitdb"."sys_oper_log"."oper_time" IS '操作时间';
COMMENT ON TABLE "carmonitdb"."sys_oper_log" IS '操作日志记录';

-- ----------------------------
-- Table structure for sys_post
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_post";
CREATE TABLE "carmonitdb"."sys_post" (
  "post_id" int8 NOT NULL,
  "post_code" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "post_name" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "post_sort" int4 NOT NULL,
  "status" char(1) COLLATE "pg_catalog"."default" NOT NULL,
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "remark" varchar(500) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."sys_post"."post_id" IS '岗位ID';
COMMENT ON COLUMN "carmonitdb"."sys_post"."post_code" IS '岗位编码';
COMMENT ON COLUMN "carmonitdb"."sys_post"."post_name" IS '岗位名称';
COMMENT ON COLUMN "carmonitdb"."sys_post"."post_sort" IS '显示顺序';
COMMENT ON COLUMN "carmonitdb"."sys_post"."status" IS '状态（0正常 1停用）';
COMMENT ON COLUMN "carmonitdb"."sys_post"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_post"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_post"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_post"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_post"."remark" IS '备注';
COMMENT ON TABLE "carmonitdb"."sys_post" IS '岗位信息表';

-- ----------------------------
-- Table structure for sys_role
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_role";
CREATE TABLE "carmonitdb"."sys_role" (
  "role_id" int8 NOT NULL,
  "role_name" varchar(30) COLLATE "pg_catalog"."default" NOT NULL,
  "role_key" varchar(100) COLLATE "pg_catalog"."default" NOT NULL,
  "role_sort" int4 NOT NULL,
  "data_scope" char(1) COLLATE "pg_catalog"."default",
  "menu_check_strictly" int2,
  "dept_check_strictly" int2,
  "status" char(1) COLLATE "pg_catalog"."default" NOT NULL,
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "remark" varchar(500) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."sys_role"."role_id" IS '角色ID';
COMMENT ON COLUMN "carmonitdb"."sys_role"."role_name" IS '角色名称';
COMMENT ON COLUMN "carmonitdb"."sys_role"."role_key" IS '角色权限字符串';
COMMENT ON COLUMN "carmonitdb"."sys_role"."role_sort" IS '显示顺序';
COMMENT ON COLUMN "carmonitdb"."sys_role"."data_scope" IS '数据范围（1：全部数据权限 2：自定数据权限 3：本部门数据权限 4：本部门及以下数据权限）';
COMMENT ON COLUMN "carmonitdb"."sys_role"."menu_check_strictly" IS '菜单树选择项是否关联显示';
COMMENT ON COLUMN "carmonitdb"."sys_role"."dept_check_strictly" IS '部门树选择项是否关联显示';
COMMENT ON COLUMN "carmonitdb"."sys_role"."status" IS '角色状态（0正常 1停用）';
COMMENT ON COLUMN "carmonitdb"."sys_role"."del_flag" IS '删除标志（0代表存在 2代表删除）';
COMMENT ON COLUMN "carmonitdb"."sys_role"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_role"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_role"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_role"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_role"."remark" IS '备注';
COMMENT ON TABLE "carmonitdb"."sys_role" IS '角色信息表';

-- ----------------------------
-- Table structure for sys_role_dept
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_role_dept";
CREATE TABLE "carmonitdb"."sys_role_dept" (
  "role_id" int8 NOT NULL,
  "dept_id" int8 NOT NULL
)
;
COMMENT ON COLUMN "carmonitdb"."sys_role_dept"."role_id" IS '角色ID';
COMMENT ON COLUMN "carmonitdb"."sys_role_dept"."dept_id" IS '部门ID';
COMMENT ON TABLE "carmonitdb"."sys_role_dept" IS '角色和部门关联表';

-- ----------------------------
-- Table structure for sys_role_menu
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_role_menu";
CREATE TABLE "carmonitdb"."sys_role_menu" (
  "role_id" int8 NOT NULL,
  "menu_id" int8 NOT NULL
)
;
COMMENT ON COLUMN "carmonitdb"."sys_role_menu"."role_id" IS '角色ID';
COMMENT ON COLUMN "carmonitdb"."sys_role_menu"."menu_id" IS '菜单ID';
COMMENT ON TABLE "carmonitdb"."sys_role_menu" IS '角色和菜单关联表';

-- ----------------------------
-- Table structure for sys_user
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_user";
CREATE TABLE "carmonitdb"."sys_user" (
  "user_id" int8 NOT NULL,
  "user_no" int8,
  "dept_id" int8,
  "user_name" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "nick_name" varchar(50) COLLATE "pg_catalog"."default" NOT NULL,
  "user_type" varchar(2) COLLATE "pg_catalog"."default",
  "email" varchar(50) COLLATE "pg_catalog"."default",
  "phonenumber" varchar(50) COLLATE "pg_catalog"."default",
  "sex" char(1) COLLATE "pg_catalog"."default",
  "avatar" varchar(100) COLLATE "pg_catalog"."default",
  "password" varchar(100) COLLATE "pg_catalog"."default",
  "status" char(1) COLLATE "pg_catalog"."default",
  "remark" varchar(500) COLLATE "pg_catalog"."default",
  "cert_entity_id" varchar(50) COLLATE "pg_catalog"."default",
  "cert_id" varchar(100) COLLATE "pg_catalog"."default",
  "buss_id" varchar(50) COLLATE "pg_catalog"."default",
  "buss_name" varchar(100) COLLATE "pg_catalog"."default",
  "eps_name" varchar(200) COLLATE "pg_catalog"."default",
  "login_ip" varchar(128) COLLATE "pg_catalog"."default",
  "login_date" timestamp(6),
  "image_id" varchar(50) COLLATE "pg_catalog"."default",
  "del_flag" char(1) COLLATE "pg_catalog"."default",
  "create_by" varchar(64) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "update_by" varchar(64) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "tenant_id" int8
)
;
COMMENT ON COLUMN "carmonitdb"."sys_user"."user_id" IS '用户ID';
COMMENT ON COLUMN "carmonitdb"."sys_user"."user_no" IS '用户编码';
COMMENT ON COLUMN "carmonitdb"."sys_user"."dept_id" IS '部门ID';
COMMENT ON COLUMN "carmonitdb"."sys_user"."user_name" IS '用户账号';
COMMENT ON COLUMN "carmonitdb"."sys_user"."nick_name" IS '用户昵称';
COMMENT ON COLUMN "carmonitdb"."sys_user"."user_type" IS '用户类型（1机构用户2专家3供应商）';
COMMENT ON COLUMN "carmonitdb"."sys_user"."email" IS '用户邮箱';
COMMENT ON COLUMN "carmonitdb"."sys_user"."phonenumber" IS '手机号码';
COMMENT ON COLUMN "carmonitdb"."sys_user"."sex" IS '用户性别（0男 1女 2未知）';
COMMENT ON COLUMN "carmonitdb"."sys_user"."avatar" IS '头像地址';
COMMENT ON COLUMN "carmonitdb"."sys_user"."password" IS '密码';
COMMENT ON COLUMN "carmonitdb"."sys_user"."status" IS '帐号状态（0正常 1停用）';
COMMENT ON COLUMN "carmonitdb"."sys_user"."remark" IS '备注';
COMMENT ON COLUMN "carmonitdb"."sys_user"."cert_entity_id" IS '实体id';
COMMENT ON COLUMN "carmonitdb"."sys_user"."cert_id" IS '证书id(密码卡_USB)';
COMMENT ON COLUMN "carmonitdb"."sys_user"."buss_id" IS '业务id';
COMMENT ON COLUMN "carmonitdb"."sys_user"."buss_name" IS '业务名称';
COMMENT ON COLUMN "carmonitdb"."sys_user"."eps_name" IS '单位名称';
COMMENT ON COLUMN "carmonitdb"."sys_user"."login_ip" IS '最后登录IP';
COMMENT ON COLUMN "carmonitdb"."sys_user"."login_date" IS '最后登录时间';
COMMENT ON COLUMN "carmonitdb"."sys_user"."del_flag" IS '删除标志（0代表存在 2代表删除）';
COMMENT ON COLUMN "carmonitdb"."sys_user"."create_by" IS '创建者';
COMMENT ON COLUMN "carmonitdb"."sys_user"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."sys_user"."update_by" IS '更新者';
COMMENT ON COLUMN "carmonitdb"."sys_user"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."sys_user"."tenant_id" IS '租户单位id';
COMMENT ON TABLE "carmonitdb"."sys_user" IS '用户信息表';

-- ----------------------------
-- Table structure for sys_user_post
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_user_post";
CREATE TABLE "carmonitdb"."sys_user_post" (
  "user_id" int8 NOT NULL,
  "post_id" int8 NOT NULL
)
;
COMMENT ON COLUMN "carmonitdb"."sys_user_post"."user_id" IS '用户ID';
COMMENT ON COLUMN "carmonitdb"."sys_user_post"."post_id" IS '岗位ID';
COMMENT ON TABLE "carmonitdb"."sys_user_post" IS '用户与岗位关联表';

-- ----------------------------
-- Table structure for sys_user_role
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."sys_user_role";
CREATE TABLE "carmonitdb"."sys_user_role" (
  "user_id" int8 NOT NULL,
  "role_id" int8 NOT NULL
)
;
COMMENT ON COLUMN "carmonitdb"."sys_user_role"."user_id" IS '用户ID';
COMMENT ON COLUMN "carmonitdb"."sys_user_role"."role_id" IS '角色ID';
COMMENT ON TABLE "carmonitdb"."sys_user_role" IS '用户和角色关联表';

-- ----------------------------
-- Table structure for t_disaster_threshold
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."t_disaster_threshold";
CREATE TABLE "carmonitdb"."t_disaster_threshold" (
  "id" int4 NOT NULL,
  "province" varchar(10) COLLATE "pg_catalog"."default",
  "city" varchar(10) COLLATE "pg_catalog"."default",
  "county" varchar(10) COLLATE "pg_catalog"."default",
  "road_code" varchar(10) COLLATE "pg_catalog"."default",
  "road_name" varchar(50) COLLATE "pg_catalog"."default",
  "org_code" varchar(50) COLLATE "pg_catalog"."default",
  "org_name" varchar(50) COLLATE "pg_catalog"."default",
  "impact_level" char(1) COLLATE "pg_catalog"."default",
  "section_num" int4,
  "start_pile_no" varchar(50) COLLATE "pg_catalog"."default",
  "end_pile_no" varchar(50) COLLATE "pg_catalog"."default",
  "section_state" varchar(50) COLLATE "pg_catalog"."default",
  "f_twenty_four" numeric(10,2),
  "f_three" numeric(10,2),
  "g_twenty_four" numeric(10,2),
  "g_three" numeric(10,2),
  "t_twenty_four" numeric(10,2),
  "t_three" numeric(10,2),
  "linestring" text COLLATE "pg_catalog"."default",
  "creator" varchar(50) COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "updator" varchar(50) COLLATE "pg_catalog"."default",
  "update_time" timestamp(6),
  "maintain_station" varchar(255) COLLATE "pg_catalog"."default",
  "maintain_director" varchar(255) COLLATE "pg_catalog"."default",
  "engineer_manager" varchar(255) COLLATE "pg_catalog"."default",
  "vice_president" varchar(255) COLLATE "pg_catalog"."default",
  "general_manager" varchar(255) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."province" IS '省份';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."city" IS '地市';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."county" IS '区县';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."road_code" IS '路线编号';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."road_name" IS '路线名称';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."org_code" IS '路段管理单位编号';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."org_name" IS '路段管理单位名称';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."impact_level" IS '影响等级(0: 有影响, 1: 影响较大, 2: 影响严重)';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."section_num" IS '路段序号';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."start_pile_no" IS '起点桩号';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."end_pile_no" IS '终点桩号';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."section_state" IS '路段情况';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."f_twenty_four" IS 'F24';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."f_three" IS 'F3';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."g_twenty_four" IS 'G24';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."g_three" IS 'G3';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."t_twenty_four" IS 'T24';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."t_three" IS 'T3';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."linestring" IS '路径';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."creator" IS '创建人';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."create_time" IS '创建时间';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."updator" IS '更新人';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."update_time" IS '更新时间';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."maintain_station" IS '管养站及站长联系方式';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."maintain_director" IS '管养所及所长联系方式';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."engineer_manager" IS '工程部经理联系方式';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."vice_president" IS '分管副总及联系方式';
COMMENT ON COLUMN "carmonitdb"."t_disaster_threshold"."general_manager" IS '总经理及联系方式';
COMMENT ON TABLE "carmonitdb"."t_disaster_threshold" IS '高速公路灾害天气（汛期）路段分级分类管控阈值表';

-- ----------------------------
-- Table structure for zdata_location_dict
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."zdata_location_dict";
CREATE TABLE "carmonitdb"."zdata_location_dict" (
  "id" int4 NOT NULL,
  "type" varchar(64) COLLATE "pg_catalog"."default" NOT NULL,
  "name" varchar(128) COLLATE "pg_catalog"."default",
  "raw_code" varchar(128) COLLATE "pg_catalog"."default" NOT NULL,
  "standard_code" varchar(128) COLLATE "pg_catalog"."default",
  "roadcode" varchar(128) COLLATE "pg_catalog"."default",
  "roadname" varchar(128) COLLATE "pg_catalog"."default",
  "sectioncode" varchar(128) COLLATE "pg_catalog"."default",
  "sectionname" varchar(128) COLLATE "pg_catalog"."default",
  "tollcode" varchar(128) COLLATE "pg_catalog"."default",
  "tollname" varchar(128) COLLATE "pg_catalog"."default",
  "orgcode" varchar(128) COLLATE "pg_catalog"."default",
  "orgname" varchar(128) COLLATE "pg_catalog"."default",
  "created_at" timestamp(6),
  "updated_at" timestamp(6),
  "latitude" numeric(20,17),
  "longitude" numeric(20,17),
  "pile_no_k" varchar(200) COLLATE "pg_catalog"."default",
  "pile_no" varchar(200) COLLATE "pg_catalog"."default",
  "remark" varchar(100) COLLATE "pg_catalog"."default",
  "direction" varchar(8) COLLATE "pg_catalog"."default"
)
;

-- ----------------------------
-- Table structure for zdata_trail_fitting
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."zdata_trail_fitting";
CREATE TABLE "carmonitdb"."zdata_trail_fitting" (
  "cid" varchar(100) COLLATE "pg_catalog"."default" NOT NULL,
  "enaxlecount" int2,
  "entime" timestamp(6),
  "entolllaneid" text COLLATE "pg_catalog"."default",
  "entollstationid" text COLLATE "pg_catalog"."default",
  "entollstationname" text COLLATE "pg_catalog"."default",
  "envehicleclass" int2,
  "envehicleid" text COLLATE "pg_catalog"."default",
  "envehicletype" int2,
  "enweight" int4,
  "extime" timestamp(6),
  "extolllaneid" text COLLATE "pg_catalog"."default",
  "extollstationid" text COLLATE "pg_catalog"."default",
  "extollstationname" text COLLATE "pg_catalog"."default",
  "exvehicleclass" int2,
  "exvehicleid" text COLLATE "pg_catalog"."default",
  "exvehicletype" int2,
  "exweight" int4,
  "trailpoints" text COLLATE "pg_catalog"."default" NOT NULL
)
;
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."cid" IS '轨迹唯一标识（cid）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."enaxlecount" IS '入口车轴数';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."entime" IS '入口时间';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."entolllaneid" IS '入口车道编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."entollstationid" IS '入口收费站编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."entollstationname" IS '入口收费站名称';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."envehicleclass" IS '入口车型分类（收费车型）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."envehicleid" IS '入口车辆编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."envehicletype" IS '入口车辆类型代码';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."enweight" IS '入口称重（kg）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."extime" IS '出口时间（分区键）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."extolllaneid" IS '出口车道编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."extollstationid" IS '出口收费站编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."extollstationname" IS '出口收费站名称';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."exvehicleclass" IS '出口车型分类（收费车型）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."exvehicleid" IS '出口车辆编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."exvehicletype" IS '出口车辆类型代码';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."exweight" IS '出口称重（kg）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_fitting"."trailpoints" IS '拟合轨迹点集合';
COMMENT ON TABLE "carmonitdb"."zdata_trail_fitting" IS '车辆出入口拟合轨迹表（日分区，按 extime 分区）';

-- ----------------------------
-- Table structure for zdata_trail_tracks
-- ----------------------------
DROP TABLE IF EXISTS "carmonitdb"."zdata_trail_tracks";
CREATE TABLE "carmonitdb"."zdata_trail_tracks" (
  "uuid" varchar(255) COLLATE "pg_catalog"."default",
  "type" int2,
  "point_count" int4,
  "plate_key" varchar(255) COLLATE "pg_catalog"."default",
  "enter_time" timestamp(6),
  "exit_time" timestamp(6),
  "trail_points" text COLLATE "pg_catalog"."default",
  "create_time" timestamp(6),
  "enter_locationcode" varchar(255) COLLATE "pg_catalog"."default",
  "exit_locationcode" varchar(255) COLLATE "pg_catalog"."default",
  "track_josn" text COLLATE "pg_catalog"."default",
  "enaxlecount" int4,
  "entolllaneid" varchar(500) COLLATE "pg_catalog"."default",
  "entollstationid" varchar(500) COLLATE "pg_catalog"."default",
  "entollstationname" varchar(500) COLLATE "pg_catalog"."default",
  "envehicleclass" varchar(10) COLLATE "pg_catalog"."default",
  "envehicleid" varchar(100) COLLATE "pg_catalog"."default",
  "envehicletype" varchar(10) COLLATE "pg_catalog"."default",
  "enweight" numeric(19,2),
  "extolllaneid" varchar(500) COLLATE "pg_catalog"."default",
  "extollstationid" varchar(500) COLLATE "pg_catalog"."default",
  "extollstationname" varchar(255) COLLATE "pg_catalog"."default",
  "exvehicleclass" varchar(10) COLLATE "pg_catalog"."default",
  "exvehicleid" varchar(100) COLLATE "pg_catalog"."default",
  "exvehicletype" varchar(10) COLLATE "pg_catalog"."default",
  "exweight" numeric(19,2),
  "start_lon" varchar(200) COLLATE "pg_catalog"."default",
  "strat_lat" varchar(200) COLLATE "pg_catalog"."default",
  "end_lon" varchar(200) COLLATE "pg_catalog"."default",
  "end_lat" varchar(200) COLLATE "pg_catalog"."default"
)
;
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."uuid" IS '唯一标识符（分布键，用于保证轨迹全局唯一）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."type" IS '轨迹类型（如 0=不完整, 1=完整，后续可扩展更多状态码）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."point_count" IS '轨迹点数量（记录该轨迹包含多少个点）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."plate_key" IS '车牌唯一标识（可脱敏/加密存储，用于车辆关联）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."enter_time" IS '进入时间（分区键，月度分区粒度）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."exit_time" IS '离开时间（轨迹结束时间）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."trail_points" IS '轨迹点集合，推荐存 JSON 格式，包含坐标/时间/速度等信息';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."create_time" IS '记录创建时间（默认 NOW()，用于数据入库追踪）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."enter_locationcode" IS '进入位置code';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."exit_locationcode" IS '离开位置code';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."track_josn" IS '集合详情';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."enaxlecount" IS '入口车轴数';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."entolllaneid" IS '入口车道编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."entollstationid" IS '入口收费站编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."entollstationname" IS '入口收费站名称';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."envehicleclass" IS '入口车型分类（收费车型）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."envehicleid" IS '入口车辆编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."envehicletype" IS '入口车辆类型代码';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."enweight" IS '入口称重（kg）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."extolllaneid" IS '出口车道编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."extollstationid" IS '出口收费站编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."extollstationname" IS '出口收费站名称';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."exvehicleclass" IS '出口车型分类';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."exvehicleid" IS '出口车辆编号';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."exvehicletype" IS '出口车辆类型代码';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."exweight" IS '出口称重（kg）';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."start_lon" IS '起点信息';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."strat_lat" IS '入口收费站维度';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."end_lon" IS '终点信息';
COMMENT ON COLUMN "carmonitdb"."zdata_trail_tracks"."end_lat" IS '出口收费站维度';
COMMENT ON TABLE "carmonitdb"."zdata_trail_tracks" IS '轨迹数据表（分区父表，按 enter_time 月度分区，uuid 哈希分布）';

-- ----------------------------
-- Primary Key structure for table buss_test
-- ----------------------------
ALTER TABLE "carmonitdb"."buss_test" ADD CONSTRAINT "buss_test_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Primary Key structure for table car_aduit_free
-- ----------------------------
ALTER TABLE "carmonitdb"."car_aduit_free" ADD CONSTRAINT "car_aduit_free_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Indexes structure for table car_confim_free
-- ----------------------------
CREATE INDEX "car_confim_car_no" ON "carmonitdb"."car_confim_free" USING btree (
  "car_no" COLLATE "pg_catalog"."default" "pg_catalog"."text_ops" ASC NULLS LAST
);

-- ----------------------------
-- Primary Key structure for table car_confim_free
-- ----------------------------
ALTER TABLE "carmonitdb"."car_confim_free" ADD CONSTRAINT "car_confim_free_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Indexes structure for table car_except_record
-- ----------------------------
CREATE INDEX "exceptrecord_car_no" ON "carmonitdb"."car_except_record" USING btree (
  "car_no" COLLATE "pg_catalog"."default" "pg_catalog"."text_ops" ASC NULLS LAST
);
CREATE INDEX "exceptrecord_in_time" ON "carmonitdb"."car_except_record" USING btree (
  "in_time" "pg_catalog"."timestamp_ops" ASC NULLS LAST
);
CREATE INDEX "exceptrecord_status" ON "carmonitdb"."car_except_record" USING btree (
  "status" COLLATE "pg_catalog"."default" "pg_catalog"."text_ops" ASC NULLS LAST
);

-- ----------------------------
-- Primary Key structure for table car_except_record
-- ----------------------------
ALTER TABLE "carmonitdb"."car_except_record" ADD CONSTRAINT "car_except_record_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Primary Key structure for table car_fee_record
-- ----------------------------
ALTER TABLE "carmonitdb"."car_fee_record" ADD CONSTRAINT "car_fee_record_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Indexes structure for table car_info
-- ----------------------------
CREATE INDEX "carinfo_car_no" ON "carmonitdb"."car_info" USING btree (
  "car_no" COLLATE "pg_catalog"."default" "pg_catalog"."text_ops" ASC NULLS LAST
);
CREATE INDEX "carinfo_escaped_type" ON "carmonitdb"."car_info" USING btree (
  "escaped_type" COLLATE "pg_catalog"."default" "pg_catalog"."text_ops" ASC NULLS LAST
);
CREATE INDEX "carinfo_status" ON "carmonitdb"."car_info" USING btree (
  "status" COLLATE "pg_catalog"."default" "pg_catalog"."text_ops" ASC NULLS LAST
);

-- ----------------------------
-- Primary Key structure for table car_info
-- ----------------------------
ALTER TABLE "carmonitdb"."car_info" ADD CONSTRAINT "car_info_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Primary Key structure for table car_query_log
-- ----------------------------
ALTER TABLE "carmonitdb"."car_query_log" ADD CONSTRAINT "car_query_log_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Primary Key structure for table car_route_detail
-- ----------------------------
ALTER TABLE "carmonitdb"."car_route_detail" ADD CONSTRAINT "car_route_detail_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Primary Key structure for table car_route_info
-- ----------------------------
ALTER TABLE "carmonitdb"."car_route_info" ADD CONSTRAINT "car_route_info_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Primary Key structure for table car_split_record
-- ----------------------------
ALTER TABLE "carmonitdb"."car_split_record" ADD CONSTRAINT "car_split_record_pkey" PRIMARY KEY ("id");

-- ----------------------------
-- Indexes structure for table car_suspicious
-- ----------------------------
CREATE INDEX "suspicious_car_no" ON "carmonitdb"."car_suspicious" USING btree (
  "car_no" COLLATE "pg_catalog"."default" "pg_catalog"."text_ops" ASC NULLS LAST
);
CREATE INDEX "suspicious_check_status" ON "carmonitdb"."car_suspicious" USING btree (
  "check_status" COLLATE "pg_catalog"."default" "pg_catalog"."text_ops" ASC NULLS LAST
);
CREATE INDEX "suspicious_in_time" ON "carmonitdb"."car_suspicious" USING btree (
  "in_time" "pg_catalog"."timestamp_ops" ASC NULLS LAST
);
CREATE INDEX "suspicious_out_time" ON "carmonitdb"."car_suspicious" USING btree (
  "out_time" "pg_catalog"."timestamp_ops" ASC NULLS LAST
);

-- ----------------------------
-- Primary Key structure for table car_suspicious
-- ----------------------------
ALTER TABLE "carmonitdb"."car_suspicious" ADD CONSTRAINT "car_suspicious_pkey" PRIMARY KEY ("id");

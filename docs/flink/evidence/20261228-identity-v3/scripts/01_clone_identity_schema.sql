DROP SCHEMA IF EXISTS jl_identity CASCADE;
CREATE SCHEMA jl_identity;
SET search_path = jl_identity;
-- 字典/维表：全量拷贝
CREATE TABLE jl_identity.zdata_location_dict (LIKE jl_data01.zdata_location_dict INCLUDING ALL);
INSERT INTO jl_identity.zdata_location_dict SELECT * FROM jl_data01.zdata_location_dict;
CREATE TABLE jl_identity.ods_szdn_gantry (LIKE jl_data01.ods_szdn_gantry INCLUDING ALL);
INSERT INTO jl_identity.ods_szdn_gantry SELECT * FROM jl_data01.ods_szdn_gantry;
CREATE TABLE jl_identity.ods_szdn_gantry_ip (LIKE jl_data01.ods_szdn_gantry_ip INCLUDING ALL);
INSERT INTO jl_identity.ods_szdn_gantry_ip SELECT * FROM jl_data01.ods_szdn_gantry_ip;
CREATE TABLE jl_identity.ods_szdn_section (LIKE jl_data01.ods_szdn_section INCLUDING ALL);
INSERT INTO jl_identity.ods_szdn_section SELECT * FROM jl_data01.ods_szdn_section;
CREATE TABLE jl_identity.ods_szdn_toll (LIKE jl_data01.ods_szdn_toll INCLUDING ALL);
INSERT INTO jl_identity.ods_szdn_toll SELECT * FROM jl_data01.ods_szdn_toll;
CREATE TABLE jl_identity.ods_szdn_toll_station_ip (LIKE jl_data01.ods_szdn_toll_station_ip INCLUDING ALL);
INSERT INTO jl_identity.ods_szdn_toll_station_ip SELECT * FROM jl_data01.ods_szdn_toll_station_ip;
CREATE TABLE jl_identity.ods_szdn_service (LIKE jl_data01.ods_szdn_service INCLUDING ALL);
INSERT INTO jl_identity.ods_szdn_service SELECT * FROM jl_data01.ods_szdn_service;
CREATE TABLE jl_identity.dim_toll (LIKE jl_data01.dim_toll INCLUDING ALL);
INSERT INTO jl_identity.dim_toll SELECT * FROM jl_data01.dim_toll;
CREATE TABLE jl_identity.dim_location (LIKE jl_data01.dim_location INCLUDING ALL);
INSERT INTO jl_identity.dim_location SELECT * FROM jl_data01.dim_location;
CREATE TABLE jl_identity.dim_gantry (LIKE jl_data01.dim_gantry INCLUDING ALL);
INSERT INTO jl_identity.dim_gantry SELECT * FROM jl_data01.dim_gantry;
CREATE TABLE jl_identity.dim_section (LIKE jl_data01.dim_section INCLUDING ALL);
INSERT INTO jl_identity.dim_section SELECT * FROM jl_data01.dim_section;
CREATE TABLE jl_identity.dim_road (LIKE jl_data01.dim_road INCLUDING ALL);
INSERT INTO jl_identity.dim_road SELECT * FROM jl_data01.dim_road;
CREATE TABLE jl_identity.dim_service_area (LIKE jl_data01.dim_service_area INCLUDING ALL);
INSERT INTO jl_identity.dim_service_area SELECT * FROM jl_data01.dim_service_area;
CREATE TABLE jl_identity.dim_plate_color (LIKE jl_data01.dim_plate_color INCLUDING ALL);
INSERT INTO jl_identity.dim_plate_color SELECT * FROM jl_data01.dim_plate_color;
CREATE TABLE jl_identity.dim_org (LIKE jl_data01.dim_org INCLUDING ALL);
INSERT INTO jl_identity.dim_org SELECT * FROM jl_data01.dim_org;
-- 目标表：仅结构
CREATE TABLE jl_identity.ods_rt_szdn_snapshot_flow_addcode (LIKE jl_data01.ods_rt_szdn_snapshot_flow_addcode INCLUDING ALL);
CREATE TABLE jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode (LIKE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode INCLUDING ALL);
CREATE TABLE jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext (LIKE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext INCLUDING ALL);
CREATE TABLE jl_identity.ods_rt_szdn_snapshot_flow_stationcapture_addcode (LIKE jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode INCLUDING ALL);
CREATE TABLE jl_identity.ods_cxzt_fwqclls (LIKE jl_data01.ods_cxzt_fwqclls INCLUDING ALL);
CREATE TABLE jl_identity.ods_szdn_province_border_vehicle_weight_newstructure (LIKE jl_data01.ods_szdn_province_border_vehicle_weight_newstructure INCLUDING ALL);
CREATE TABLE jl_identity.ods_lwzxsfsj_fee_records_01 (LIKE jl_data01.ods_lwzxsfsj_fee_records_01 INCLUDING ALL);
CREATE TABLE jl_identity.ods_lwzxsfsj_fee_records_01_ext (LIKE jl_data01.ods_lwzxsfsj_fee_records_01_ext INCLUDING ALL);
CREATE TABLE jl_identity.ods_lwzxsfsj_fee_station_enter_01 (LIKE jl_data01.ods_lwzxsfsj_fee_station_enter_01 INCLUDING ALL);
CREATE TABLE jl_identity.ods_lwzxsfsj_fee_station_enter_01_ext (LIKE jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext INCLUDING ALL);
CREATE TABLE jl_identity.ods_lwzxsfsj_fee_station_exit_01 (LIKE jl_data01.ods_lwzxsfsj_fee_station_exit_01 INCLUDING ALL);
CREATE TABLE jl_identity.ods_lwzxsfsj_fee_station_exit_01_ext (LIKE jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext INCLUDING ALL);
CREATE TABLE jl_identity.zdata_trail_fitting (LIKE jl_data01.zdata_trail_fitting INCLUDING ALL);
-- 2026-12-28 补：opt2 映射字典依赖 dim_obu（obu_id 外键）与 opt2_code_map（码表 domain/raw_value/code）
CREATE TABLE jl_identity.dim_obu (LIKE jl_data01.dim_obu INCLUDING ALL);
INSERT INTO jl_identity.dim_obu SELECT * FROM jl_data01.dim_obu;
CREATE TABLE jl_identity.opt2_code_map (LIKE jl_data01.opt2_code_map INCLUDING ALL);
INSERT INTO jl_identity.opt2_code_map SELECT * FROM jl_data01.opt2_code_map;

-- 67/68 号设计：版本增量表与 cid 锚点表
CREATE TABLE jl_identity.zdata_trail_fitting_patch (LIKE jl_data01.zdata_trail_fitting_patch INCLUDING ALL);
CREATE TABLE jl_identity.zdata_trail_cid_anchor (LIKE jl_data01.zdata_trail_cid_anchor INCLUDING ALL);

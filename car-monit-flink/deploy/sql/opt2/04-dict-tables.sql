-- ============================================================================
-- opt2 字典/维度表（事实表去名称列后的还原落点）
-- 依据：docs/flink/31 §4、docs/flink/33 §4
-- 说明：
--   1) 事实表只存 *_id smallint/integer；名称/桩号/经纬度/URL 等属性放这里。
--   2) 维表行数都在万级以下，可全量常驻应用缓存；Flink 维表 join 或 API
--      查询时按 id 回填名称，不改变历史事实行的存储布局。
--   3) zdata_location_dict 是现网已有的位置字典；新增 location_id 主键供
--      轨迹点 codec v2 引用（point.location_id -> dim_location.location_id）。
-- ============================================================================
SET search_path TO jl_data01;

CREATE TABLE IF NOT EXISTS dim_gantry (
  gantry_id smallint PRIMARY KEY,
  gantry_code varchar(32) NOT NULL UNIQUE,
  gantry_name varchar(128),
  road_id smallint,
  section_id smallint,
  toll_id smallint,
  org_id smallint,
  hex_code varchar(32),
  pile_no varchar(32),
  lon integer,
  lat integer,
  device_ip integer
);
COMMENT ON TABLE dim_gantry IS '门架维度：事实表 gantry_id/road_id/section_id/toll_id/org_id 的还原源';

CREATE TABLE IF NOT EXISTS dim_road (
  road_id smallint PRIMARY KEY,
  road_code varchar(32) NOT NULL UNIQUE,
  road_name varchar(128)
);
COMMENT ON TABLE dim_road IS '路段维度';

CREATE TABLE IF NOT EXISTS dim_section (
  section_id smallint PRIMARY KEY,
  section_code varchar(32) NOT NULL UNIQUE,
  section_name varchar(128)
);
COMMENT ON TABLE dim_section IS '片区/路段段维度';

CREATE TABLE IF NOT EXISTS dim_toll (
  toll_id smallint PRIMARY KEY,
  toll_code varchar(32) NOT NULL UNIQUE,
  toll_name varchar(128),
  org_id smallint
);
COMMENT ON TABLE dim_toll IS '收费站维度';

CREATE TABLE IF NOT EXISTS dim_org (
  org_id smallint PRIMARY KEY,
  org_code varchar(32) NOT NULL UNIQUE,
  org_name varchar(128)
);
COMMENT ON TABLE dim_org IS '管理机构维度';

CREATE TABLE IF NOT EXISTS dim_service_area (
  service_id smallint PRIMARY KEY,
  service_name varchar(128),
  ip_address integer
);
COMMENT ON TABLE dim_service_area IS '服务区维度';

CREATE TABLE IF NOT EXISTS dim_obu (
  obu_id integer PRIMARY KEY,
  obu_sn varchar(32),
  obu_mac bytea,
  plate varchar(16)
);
COMMENT ON TABLE dim_obu IS 'OBU 维度（收费流水 obu_id 的还原源）';

-- 位置字典（轨迹点 location_id 的还原源；与现网 zdata_location_dict 对应）
CREATE TABLE IF NOT EXISTS dim_location (
  location_id integer PRIMARY KEY,
  location_type smallint,
  location_code varchar(64),
  name varchar(128),
  road_id smallint,
  section_id smallint,
  toll_id smallint,
  org_id smallint,
  pile_no varchar(32),
  lon integer,
  lat integer,
  device_ip integer
);
COMMENT ON TABLE dim_location IS '轨迹点位置字典：location_id -> locationCode/名称/桩号/经纬度';
CREATE INDEX IF NOT EXISTS ix_dim_location_code ON dim_location (location_code);

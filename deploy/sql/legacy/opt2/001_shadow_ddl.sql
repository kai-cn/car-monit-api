-- ============================================================================
-- opt2 迁移落地 001：影子表 DDL（雪花 big_id 物理主键 + 修正 36 号文档 B1~B7）
-- 目标库：WSL cmt-pg18 / traffic / schema jl_data01（PostgreSQL 18.7）
-- 说明：
--   1) 本脚本可重复执行：先 DROP 影子对象（*_opt2 / dim_* / opt2_* 元数据）再重建，
--      不触碰 legacy 表（jl_data01 下无后缀的原表）。
--   2) 与 car-monit-flink/deploy/sql/opt2/*.sql 的差异（对应 36 号文档阻塞项）：
--      - B1/B2/B4：影子表列名与 legacy 映射后的最终列一致；轨迹保留 UNIQUE(cid, extime)；
--      - B3：zdata_trail_fitting_opt2 按 extime 日分区，PK(big_id, extime)、UNIQUE(cid, extime)
--            均包含分区键；
--      - B5：search_sync_outbox_opt2 统一为单一物理表（13 列，status smallint，0=PENDING）；
--      - B6：enter/exit terminal_no/terminal_trans_no 改 bigint（hex 原值可逆保留）；
--            fee.rate_version 保留 smallint 但经 opt2_code_map('fee_rate_version') 无损映射；
--            weight.vehicle_color/vehicle_type 经 opt2_code_map 映射；
--      - B7：新建 ods_raw_event_archive_opt2；dim_service_area 补 service_code；weight.location_id
--            改 integer 与 dim_location.location_id 对齐；
--      - 雪花主键：11 张表全部以 big_id bigint（64 位雪花）为物理主键，原业务键保留唯一约束。
-- ============================================================================
SET search_path TO jl_data01;

-- ---------- 0. 清理旧影子对象（可重复执行） ----------
DROP TABLE IF EXISTS
  ods_rt_szdn_snapshot_flow_addcode_opt2,
  ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2,
  ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2,
  ods_lwzxsfsj_fee_records_01_opt2,
  ods_lwzxsfsj_fee_station_enter_01_opt2,
  ods_lwzxsfsj_fee_station_exit_01_opt2,
  ods_szdn_province_border_vehicle_weight_newstructure_opt2,
  ods_cxzt_fwqclls_opt2,
  zdata_trail_fitting_opt2,
  search_sync_outbox_opt2,
  ods_raw_event_archive_opt2,
  ods_rt_szdn_snapshot_flow_provcapture_addcode_ext_opt2,
  ods_lwzxsfsj_fee_records_01_ext_opt2,
  ods_lwzxsfsj_fee_station_enter_01_ext_opt2,
  ods_lwzxsfsj_fee_station_exit_01_ext_opt2,
  dim_gantry, dim_road, dim_section, dim_toll, dim_org, dim_service_area, dim_obu, dim_location,
  opt2_migration_progress, opt2_id_map, opt2_id_alloc, opt2_code_map, opt2_unmapped,
  opt2_validation_results
CASCADE;
DROP FUNCTION IF EXISTS opt2_snowflake_encode(bigint, integer, integer);
DROP FUNCTION IF EXISTS opt2_snowflake_decode(bigint);
DROP FUNCTION IF EXISTS opt2_ip2int(text);
DROP FUNCTION IF EXISTS opt2_hex2bigint(text);
DROP FUNCTION IF EXISTS opt2_smallint(text);

-- ---------- 1. 迁移元数据表 ----------
CREATE TABLE opt2_migration_progress (
  table_name  text PRIMARY KEY,
  legacy_rows bigint,
  opt2_rows   bigint,
  checksum    text,
  status      text NOT NULL,
  finished_at timestamptz DEFAULT now()
);

CREATE TABLE opt2_id_map (
  table_name  text NOT NULL,
  old_key     text NOT NULL,
  new_big_id  bigint NOT NULL,
  reason      text,
  PRIMARY KEY (table_name, old_key)
);
CREATE INDEX ix_opt2_id_map_new ON opt2_id_map (table_name, new_big_id);

-- 迁移期临时分配表：Python 生成雪花 ID 后写入，SQL 变换按 old_key 关联取 big_id
CREATE TABLE opt2_id_alloc (
  table_name  text NOT NULL,
  old_key     text NOT NULL,
  new_big_id  bigint NOT NULL,
  event_ts    timestamptz,
  PRIMARY KEY (table_name, old_key)
);
CREATE UNIQUE INDEX uq_opt2_id_alloc_new ON opt2_id_alloc (table_name, new_big_id);

CREATE TABLE opt2_code_map (
  domain    text NOT NULL,
  raw_value text NOT NULL,
  code      smallint NOT NULL,
  note      text,
  PRIMARY KEY (domain, raw_value)
);
CREATE UNIQUE INDEX uq_opt2_code_map_code ON opt2_code_map (domain, code);

CREATE TABLE opt2_unmapped (
  table_name text NOT NULL,
  column_name text NOT NULL,
  raw_value  text,
  row_count  bigint,
  resolution text
);

CREATE TABLE opt2_validation_results (
  seq bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  check_name text NOT NULL,
  expected   text,
  actual     text,
  passed     boolean NOT NULL,
  checked_at timestamptz DEFAULT now()
);

-- ---------- 2. 雪花 ID 编解码（与四端生成器布局一致） ----------
-- 1 位符号(0) | 41 位毫秒(epoch=1704067200000=2024-01-01T00:00:00Z) | 10 位 worker | 12 位序列
CREATE OR REPLACE FUNCTION opt2_snowflake_encode(p_ts_ms bigint, p_worker_id integer, p_seq integer)
RETURNS bigint LANGUAGE sql IMMUTABLE AS $fn$
  SELECT (((p_ts_ms - 1704067200000) & 2199023255551) << 22)
       | ((p_worker_id & 1023) << 12)
       | (p_seq & 4095);
$fn$;

CREATE OR REPLACE FUNCTION opt2_snowflake_decode(p_id bigint)
RETURNS TABLE (ts timestamptz, worker_id integer, seq integer) LANGUAGE sql IMMUTABLE AS $fn$
  SELECT to_timestamp((((p_id >> 22) & 2199023255551) + 1704067200000) / 1000.0),
         ((p_id >> 12) & 1023)::integer,
         (p_id & 4095)::integer;
$fn$;

-- IPv4 文本 → int4（非法/空返回 NULL）
-- 注意：IPv4 无符号 32 位值在 >=128.0.0.0 时会超出 PG int4 上限，这里按二进制补码存为有符号 int4
-- （172.16.x.x 等会得到负数），与 Java int/InetAddress 语义一致且可逆（v & 0xFFFFFFFF）。
CREATE OR REPLACE FUNCTION opt2_ip2int(p text) RETURNS integer LANGUAGE sql IMMUTABLE AS $fn$
  SELECT CASE WHEN p ~ '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$' THEN
           (SELECT CASE WHEN v >= 2147483648 THEN (v - 4294967296)::integer ELSE v::integer END
              FROM (SELECT split_part(p, '.', 1)::bigint * 16777216 + split_part(p, '.', 2)::bigint * 65536
                         + split_part(p, '.', 3)::bigint * 256 + split_part(p, '.', 4)::bigint AS v) x)
         END;
$fn$;

-- 十六进制串 → bigint（最多 12 位 hex，等价 bit(48)，非法返回 NULL）
CREATE OR REPLACE FUNCTION opt2_hex2bigint(p text) RETURNS bigint LANGUAGE sql IMMUTABLE AS $fn$
  SELECT CASE WHEN p IS NOT NULL AND p ~ '^[0-9A-Fa-f]+$' AND length(p) <= 12
              THEN ('x' || lpad(p, 12, '0'))::bit(48)::bigint END;
$fn$;

-- 文本整数字面量 → smallint（非法/空返回 NULL）
CREATE OR REPLACE FUNCTION opt2_smallint(p text) RETURNS smallint LANGUAGE sql IMMUTABLE AS $fn$
  SELECT CASE WHEN btrim(p) ~ '^-?[0-9]+$' THEN btrim(p)::smallint END;
$fn$;

-- ---------- 3. 字典/维度表（04-dict-tables.sql 修正版） ----------
CREATE TABLE dim_road (
  road_id   smallint PRIMARY KEY,
  road_code varchar(32) NOT NULL UNIQUE,
  road_name varchar(128)
);
COMMENT ON TABLE dim_road IS '路段维度（opt2 迁移落地；来源：gantry/section/service/location_dict/事实表 roadcode+roadname）';

CREATE TABLE dim_section (
  section_id   smallint PRIMARY KEY,
  section_code varchar(32) NOT NULL UNIQUE,
  section_name varchar(128)
);
COMMENT ON TABLE dim_section IS '片区/路段段维度（来源：ods_szdn_section/location_dict/事实表 sectioncode+sectionname）';

CREATE TABLE dim_org (
  org_id   smallint PRIMARY KEY,
  org_code varchar(32) NOT NULL UNIQUE,
  org_name varchar(128)
);
COMMENT ON TABLE dim_org IS '管理机构维度（来源：ods_yhgl_v_base_org/location_dict/事实表 orgcode+orgname）';

CREATE TABLE dim_toll (
  toll_id   smallint PRIMARY KEY,
  toll_code varchar(32) NOT NULL UNIQUE,
  toll_name varchar(128),
  org_id    smallint,
  hex_code  varchar(32),
  source    varchar(32)
);
COMMENT ON TABLE dim_toll IS '收费站维度（来源：ods_szdn_toll/zdata_location_dict/事实表站码+站名/收费流水 entollstationhex 补码）';

CREATE TABLE dim_gantry (
  gantry_id   smallint PRIMARY KEY,
  gantry_code varchar(32) NOT NULL UNIQUE,
  gantry_name varchar(128),
  road_id     smallint,
  section_id  smallint,
  toll_id     smallint,
  org_id      smallint,
  hex_code    varchar(32),
  pile_no     varchar(32),
  lon         integer,
  lat         integer,
  device_ip   integer
);
COMMENT ON TABLE dim_gantry IS '门架维度：来源 ods_szdn_gantry/gantry_ip/location_dict/事实表（addcode、fee.gantryid 补码）';

CREATE TABLE dim_service_area (
  service_id   smallint PRIMARY KEY,
  service_code varchar(32) NOT NULL UNIQUE,
  service_name varchar(128),
  ip_address   integer
);
COMMENT ON TABLE dim_service_area IS '服务区维度（补 service_code 列；来源 ods_szdn_service + zdata_location_dict service）';

CREATE TABLE dim_obu (
  obu_id  integer PRIMARY KEY,
  obu_sn  varchar(32) UNIQUE,
  obu_mac bytea,
  plate   varchar(16)
);
COMMENT ON TABLE dim_obu IS 'OBU 维度（来源：fee_records.obusn/obumac 382 个 distinct）';

CREATE TABLE dim_location (
  location_id   integer PRIMARY KEY,
  location_type smallint,
  location_code varchar(64),
  name          varchar(128),
  road_id       smallint,
  section_id    smallint,
  toll_id       smallint,
  org_id        smallint,
  pile_no       varchar(32),
  lon           integer,
  lat           integer,
  device_ip     integer
);
COMMENT ON TABLE dim_location IS '轨迹点位置字典：zdata_location_dict(1644) 沿用原 id + gantry 补码 + 轨迹点/称重未收录位置兜底';
CREATE INDEX ix_dim_location_code ON dim_location (location_code);
CREATE INDEX ix_dim_location_name ON dim_location (name);

-- ---------- 4. 11 张 opt2 影子表 ----------

-- 4.1 门架抓拍（26 列）
CREATE TABLE ods_rt_szdn_snapshot_flow_addcode_opt2 (
  big_id           bigint NOT NULL,
  snapshottime     timestamp(6),
  receivedtime     timestamp(6),
  loadtime         timestamp(6),
  lon              integer,
  lat              integer,
  device_ip        integer,
  siteid           smallint,
  gantry_id        smallint,
  road_id          smallint,
  section_id       smallint,
  toll_id          smallint,
  org_id           smallint,
  laneid           smallint,
  plate_color      smallint,
  plate_type       smallint,
  plate_confidence smallint,
  car_brand        smallint,
  car_color        smallint,
  car_type         smallint,
  direction        smallint,
  gradelevel       smallint,
  datasource       smallint,
  cameratype       smallint,
  plate            varchar(16),
  datauuid         uuid,
  snap_picture_path varchar(512),
  CONSTRAINT pk_opt2_flow_gantry PRIMARY KEY (big_id)
);
CREATE UNIQUE INDEX uq_opt2_flow_gantry_datauuid ON ods_rt_szdn_snapshot_flow_addcode_opt2 (datauuid);
CREATE INDEX ix_opt2_flow_gantry_time ON ods_rt_szdn_snapshot_flow_addcode_opt2 USING brin (snapshottime) WITH (pages_per_range = 32);
CREATE INDEX ix_opt2_flow_gantry_plate_time ON ods_rt_szdn_snapshot_flow_addcode_opt2 (plate, snapshottime);

-- 4.2 省界抓拍（38 列）
CREATE TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2 (
  big_id             bigint NOT NULL,
  headcapturetime    timestamp(6),
  sidecapturetime    timestamp(6),
  tailcapturetime    timestamp(6),
  uploadtime         timestamp(6),
  loadtime           timestamp(6),
  lon                integer,
  lat                integer,
  device_ip          integer,
  siteid             smallint,
  gantry_id          smallint,
  plate_color        smallint,
  tail_plate_color   smallint,
  speed              smallint,
  car_model_code     smallint,
  car_class          smallint,
  axle_count         smallint,
  car_weight         smallint,
  car_length         smallint,
  car_height         smallint,
  wheel_base         smallint,
  wheel_count        smallint,
  head_lane          smallint,
  tail_lane          smallint,
  side_lane          smallint,
  head_direction     smallint,
  side_direction     smallint,
  datasource         smallint,
  result_type        smallint,
  cover              smallint,
  env_state          smallint,
  avg_authority      smallint,
  first_authority    smallint,
  grade_level        smallint,
  plate              varchar(16),
  tail_plate         varchar(16),
  guid               uuid,
  datauuid           uuid,
  special_vehicle    smallint,
  side_scene_type    smallint,
  head_scene_type    smallint,
  head_image         varchar(256),
  plate_image        varchar(256),
  side_image         varchar(256),
  CONSTRAINT pk_opt2_flow_prov PRIMARY KEY (big_id)
);
-- 注：prov.guid 在基准数据中存在重复（356 行仅 354 个 distinct），故不建唯一约束，仅保留 datauuid 唯一
CREATE UNIQUE INDEX uq_opt2_flow_prov_datauuid ON ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2 (datauuid);
CREATE INDEX ix_opt2_flow_prov_time ON ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2 (headcapturetime);

-- 4.3 收费站抓拍（22 列）
CREATE TABLE ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2 (
  big_id           bigint NOT NULL,
  snapshottime     timestamp(6),
  receivedtime     timestamp(6),
  loadtime         timestamp(6),
  toll_id          smallint,
  org_id           integer,
  device_ip        integer,
  siteid           smallint,
  laneid           smallint,
  plate_color      smallint,
  plate_type       smallint,
  plate_confidence smallint,
  car_brand        smallint,
  car_color        smallint,
  car_type         smallint,
  cardirection     smallint,
  maindirection    smallint,
  datasource       smallint,
  cameratype       smallint,
  gradelevel       smallint,
  plate            varchar(16),
  datauuid         uuid,
  snap_picture_path varchar(512),
  CONSTRAINT pk_opt2_flow_station PRIMARY KEY (big_id)
);
CREATE UNIQUE INDEX uq_opt2_flow_station_datauuid ON ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2 (datauuid);
CREATE INDEX ix_opt2_flow_station_time ON ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2 (snapshottime);

-- 4.4 收费流水（34 列；rate_version 经 opt2_code_map('fee_rate_version') 无损映射）
CREATE TABLE ods_lwzxsfsj_fee_records_01_opt2 (
  big_id           bigint NOT NULL,
  transtime        timestamp(6),
  entime           timestamp(6),
  receivetime      timestamp(6),
  lastgantrytime   timestamp(6),
  load_time        timestamp(6),
  gantry_id        smallint,
  gantry_type      smallint,
  gantry_order_num integer,
  entry_station_id smallint,
  entry_lane_id    smallint,
  plate_color      smallint,
  media_type       smallint,
  trade_type       smallint,
  trans_type       smallint,
  service_type     smallint,
  axle_count       smallint,
  total_weight     integer,
  obu_id           integer,
  fee              integer,
  pay_fee          integer,
  discount_fee     integer,
  fee_mileage      integer,
  path_fit_flag    smallint,
  match_status     smallint,
  deal_status      smallint,
  pass_state       smallint,
  obu_pass_state   smallint,
  trade_result     smallint,
  obu_trade_result smallint,
  rate_fit_count   smallint,
  rate_version     smallint,
  grade_level      smallint,
  plate            varchar(16),
  vehicle_class    smallint,
  vehicle_type     smallint,
  trans_fee        integer,
  terminal_no      bigint,
  terminal_trans_no bigint,
  entry_lane_type  smallint,
  cid              varchar(36),
  CONSTRAINT pk_opt2_flow_fee PRIMARY KEY (big_id)
);
CREATE INDEX ix_opt2_flow_fee_time ON ods_lwzxsfsj_fee_records_01_opt2 (transtime);
CREATE INDEX ix_opt2_flow_fee_plate_time ON ods_lwzxsfsj_fee_records_01_opt2 (plate, transtime);

-- 4.5 入口站流水（20 列；terminal_no/terminal_trans_no 改 bigint，B6）
CREATE TABLE ods_lwzxsfsj_fee_station_enter_01_opt2 (
  big_id             bigint NOT NULL,
  entime             timestamp(6),
  receivetime        timestamp(6),
  load_time          timestamp(6),
  entry_station_id   smallint,
  entry_lane_id      smallint,
  vehicle_class      smallint,
  vehicle_type       smallint,
  axle_count         smallint,
  en_weight          integer,
  trans_fee          integer,
  media_type         smallint,
  lane_type          smallint,
  trans_type         smallint,
  oper_id            integer,
  shift              smallint,
  grade_level        smallint,
  terminal_no        bigint,
  terminal_trans_no  bigint,
  plate              varchar(16),
  CONSTRAINT pk_opt2_flow_enter PRIMARY KEY (big_id)
);
CREATE INDEX ix_opt2_flow_enter_time ON ods_lwzxsfsj_fee_station_enter_01_opt2 (entime);

-- 4.6 出口站流水（32 列；terminal_no/terminal_trans_no 改 bigint，B6）
CREATE TABLE ods_lwzxsfsj_fee_station_exit_01_opt2 (
  big_id             bigint NOT NULL,
  entime             timestamp(6),
  extime             timestamp(6),
  receivetime        timestamp(6),
  load_time          timestamp(6),
  entry_station_id   smallint,
  entry_lane_id      smallint,
  exit_station_id    smallint,
  exit_lane_id       smallint,
  vehicle_class      smallint,
  vehicle_type       smallint,
  axle_count         smallint,
  en_weight          integer,
  ex_weight          integer,
  fee                integer,
  pay_fee            integer,
  trans_fee          integer,
  discount_fee       integer,
  fee_mileage        integer,
  fee_rate           integer,
  media_type         smallint,
  lane_type          smallint,
  trans_type         smallint,
  trans_pay_type     smallint,
  oper_id            integer,
  shift              smallint,
  grade_level        smallint,
  province_count     smallint,
  prov_trans_count   smallint,
  terminal_no        bigint,
  terminal_trans_no  bigint,
  plate              varchar(16),
  en_axle_count      smallint,
  obu_id             integer,
  CONSTRAINT pk_opt2_flow_exit PRIMARY KEY (big_id)
);
CREATE INDEX ix_opt2_flow_exit_time ON ods_lwzxsfsj_fee_station_exit_01_opt2 (extime);

-- 4.7 省界称重（23+1 列；big_id 雪花 PK，datauuid 业务唯一；location_id 改 integer 对齐 dim_location）
CREATE TABLE ods_szdn_province_border_vehicle_weight_newstructure_opt2 (
  big_id          bigint NOT NULL,
  datauuid        uuid,
  check_time      timestamp(6),
  load_time       timestamp(6),
  site_id         smallint,
  location_id     integer,
  lane_no         smallint,
  plate_color     smallint,
  plate_type      smallint,
  vehicle_color   smallint,
  vehicle_type    smallint,
  vehicle_speed   smallint,
  is_overweight   boolean,
  axle_num        smallint,
  over_weight     integer,
  vehicle_weight  integer,
  limit_weight    integer,
  axle_model      smallint,
  load_rate       smallint,
  grade_level     smallint,
  data_source     smallint,
  data_type       smallint,
  plate           varchar(16),
  axle_weights_bin bytea,
  weighing_images jsonb,
  CONSTRAINT pk_opt2_flow_weight PRIMARY KEY (big_id)
);
CREATE UNIQUE INDEX uq_opt2_flow_weight_datauuid ON ods_szdn_province_border_vehicle_weight_newstructure_opt2 (datauuid);
CREATE INDEX ix_opt2_flow_weight_plate_time ON ods_szdn_province_border_vehicle_weight_newstructure_opt2 (plate, check_time);
CREATE INDEX ix_opt2_flow_weight_time ON ods_szdn_province_border_vehicle_weight_newstructure_opt2 (check_time);

-- 4.8 服务区流水（16+1 列；big_id 雪花 PK，datauuid 业务唯一）
CREATE TABLE ods_cxzt_fwqclls_opt2 (
  big_id            bigint NOT NULL,
  crosstime         timestamp(6),
  load_time         timestamp(6),
  vehicle_brand     smallint,
  roll_vehicle_type smallint,
  direction         smallint,
  plate_type        smallint,
  danger_mark       smallint,
  axle_count        smallint,
  device_id         smallint,
  ip_address        integer,
  service_id        smallint,
  vehicle_type      smallint,
  grade_level       smallint,
  plate             varchar(16),
  datauuid          uuid,
  CONSTRAINT pk_opt2_flow_cxzt PRIMARY KEY (big_id)
);
CREATE UNIQUE INDEX uq_opt2_flow_cxzt_datauuid ON ods_cxzt_fwqclls_opt2 (datauuid);
CREATE INDEX ix_opt2_flow_cxzt_plate_time ON ods_cxzt_fwqclls_opt2 (plate, crosstime);
CREATE INDEX ix_opt2_flow_cxzt_time ON ods_cxzt_fwqclls_opt2 (crosstime);

-- 4.9 轨迹聚合表（18+1 列；按 extime 日分区；PK(big_id, extime) + UNIQUE(cid, extime)，B3/B4）
CREATE TABLE zdata_trail_fitting_opt2 (
  big_id          bigint NOT NULL,
  extime          timestamp(6) NOT NULL,
  entime          timestamp(6),
  en_station_id   smallint,
  ex_station_id   smallint,
  en_lane_id      smallint,
  ex_lane_id      smallint,
  en_axle_count   smallint,
  en_vehicle_class smallint,
  ex_vehicle_class smallint,
  en_vehicle_type smallint,
  ex_vehicle_type smallint,
  en_weight       integer,
  ex_weight       integer,
  trail_type      smallint,
  point_count     smallint,
  plate           varchar(16),
  trailpoints_bin bytea,
  cid             bytea,
  CONSTRAINT pk_opt2_trail_fitting PRIMARY KEY (big_id, extime),
  CONSTRAINT uq_opt2_trail_fitting_cid_extime UNIQUE (cid, extime)
) PARTITION BY RANGE (extime);
CREATE INDEX ix_opt2_trail_fitting_time ON zdata_trail_fitting_opt2 (extime);
CREATE INDEX ix_opt2_trail_fitting_plate_time ON zdata_trail_fitting_opt2 (plate, extime);
CREATE INDEX ix_opt2_trail_fitting_cid ON zdata_trail_fitting_opt2 (cid);

DO $part$
DECLARE
  d date;
  d0 date;
  d1 date;
BEGIN
  SELECT min(extime)::date, max(extime)::date INTO d0, d1 FROM jl_data01.zdata_trail_fitting;
  d := d0;
  WHILE d <= d1 LOOP
    EXECUTE format(
      'CREATE TABLE jl_data01.zdata_trail_fitting_p%s PARTITION OF jl_data01.zdata_trail_fitting_opt2 FOR VALUES FROM (%L) TO (%L)',
      to_char(d, 'YYYYMMDD'), d::timestamp, (d + 1)::timestamp);
    d := d + 1;
  END LOOP;
  EXECUTE 'CREATE TABLE jl_data01.zdata_trail_fitting_pdefault PARTITION OF jl_data01.zdata_trail_fitting_opt2 DEFAULT';
END
$part$;

-- 4.10 ES 同步 Outbox（13 列；status 0=PENDING；event_id uuid 唯一）
CREATE TABLE search_sync_outbox_opt2 (
  id             bigint NOT NULL,
  event_time     timestamp(6),
  created_at     timestamp(6),
  sent_at        timestamp(6),
  table_name     smallint,
  op             smallint,
  schema_version smallint,
  status         smallint,
  retry_count    smallint,
  event_id       uuid,
  pk             varchar(40),
  last_error     varchar(200),
  payload        text,
  CONSTRAINT pk_opt2_sync_outbox PRIMARY KEY (id)
);
CREATE UNIQUE INDEX uq_opt2_sync_outbox_event_id ON search_sync_outbox_opt2 (event_id);
CREATE INDEX ix_opt2_sync_outbox_pending ON search_sync_outbox_opt2 (id) WHERE status = 0;

-- 4.11 原始事件归档（13+1 列；空表起步；big_id 雪花 PK + event_id 业务唯一）
CREATE TABLE ods_raw_event_archive_opt2 (
  big_id          bigint NOT NULL,
  capture_time    timestamp(6),
  ingest_time     timestamp(6),
  created_at      timestamp(6),
  kafka_offset    bigint,
  location_code   integer,
  state_type      smallint,
  source_table    smallint,
  payload_codec   smallint,
  kafka_topic     smallint,
  kafka_partition smallint,
  plate_raw       varchar(16),
  payload_z       bytea,
  event_id        uuid,
  CONSTRAINT pk_opt2_raw_archive PRIMARY KEY (big_id)
);
CREATE UNIQUE INDEX uq_opt2_raw_archive_event_id ON ods_raw_event_archive_opt2 (event_id);
CREATE INDEX ix_opt2_raw_archive_time ON ods_raw_event_archive_opt2 (capture_time);
CREATE INDEX ix_opt2_raw_archive_plate_time ON ods_raw_event_archive_opt2 (plate_raw, capture_time);

-- ============================================================================
-- 5. 扩展明细表（重设计，见 docs/flink/39-*.md）：1:1 逻辑关联主表 big_id，承载低频审计/对账/图片元数据字段
--    说明：主表保持窄表；ext 表可独立归档/清理，按需写入（全空行不写）。无外键约束（与 opt2 无 FK 口径一致）。
-- ============================================================================

-- 5.1 省界抓拍扩展：扩展 JSON + 图片尺寸（8 列）
CREATE TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode_ext_opt2 (
  big_id            bigint NOT NULL,
  extend_attribute  jsonb,
  attached          jsonb,
  plate_image_width smallint,
  plate_image_height smallint,
  head_image_width  smallint,
  head_image_height smallint,
  side_image_width  smallint,
  side_image_height smallint,
  CONSTRAINT pk_opt2_prov_ext PRIMARY KEY (big_id)
);

-- 5.2 收费流水扩展：ETC 协议/卡片/OBU 累计值/加密摘要/计费明细（74 列）
CREATE TABLE ods_lwzxsfsj_fee_records_01_ext_opt2 (
  big_id                        bigint NOT NULL,
  algorithm_identifier          smallint,
  antenna_id                    smallint,
  balance_after                 bigint,
  balance_before                bigint,
  card_fee_sum_after            bigint,
  card_fee_sum_before           bigint,
  computer_order                smallint,
  consume_time                  integer,
  cpu_card_id                   varchar(16),
  cpu_card_type                 smallint,
  cpu_end_date                  varchar(12),
  cpu_issue_id                  varchar(16),
  cpu_net_id                    varchar(4),
  cpu_start_date                varchar(12),
  cpu_version                   varchar(2),
  discount_fee_group            varchar(128),
  fee_calc_result               smallint,
  fee_calc_special              smallint,
  fee_calc_specials             smallint,
  fee_group                     varchar(160),
  fee_info1                     varchar(384),
  fee_info2                     varchar(192),
  fee_info3                     varchar(160),
  fee_prov_begin_hex            varchar(8),
  fee_spare1                    varchar(8),
  fee_spare2                    varchar(8),
  gantry_hex_opposite           varchar(16),
  key_version                   varchar(2),
  last_gantry_hex               varchar(8),
  nocard_times_after            smallint,
  nocard_times_before           smallint,
  obu_electrical                smallint,
  obu_end_date                  varchar(8),
  obu_fee_sum_after             integer,
  obu_fee_sum_before            integer,
  obu_info_type_read            smallint,
  obu_info_type_write           smallint,
  obu_issue_id                  varchar(16),
  obu_last_gantry_hex           varchar(8),
  obu_mileage_after             integer,
  obu_mileage_before            integer,
  obu_pay_fee_sum_after         integer,
  obu_pay_fee_sum_before        integer,
  obu_prov_fee_sum_after        integer,
  obu_prov_fee_sum_before       integer,
  obu_prov_pay_fee_sum_after    integer,
  obu_prov_pay_fee_sum_before   integer,
  obu_prov_trade_succ_num_after integer,
  obu_prov_trade_succ_num_before integer,
  obu_sign                      smallint,
  obu_start_date                varchar(8),
  obu_state                     varchar(4),
  obu_total_trade_succ_num_after integer,
  obu_total_trade_succ_num_before integer,
  obu_version                   varchar(2),
  pay_fee_group                 varchar(160),
  prov_min_fee                  integer,
  province_num_after            smallint,
  province_num_before           smallint,
  rate_compute                  smallint,
  read_ciphertext_verify        smallint,
  tac                           varchar(8),
  toll_interval_id              text,
  toll_interval_sign            varchar(64),
  trade_read_ciphertext         varchar(16),
  trade_write_ciphertext        varchar(16),
  trans_no                      varchar(8),
  vehicle_height                integer,
  vehicle_length                integer,
  vehicle_seat                  varchar(8),
  vehicle_sign                  varchar(4),
  vehicle_user_type             smallint,
  vehicle_width                 integer,
  verify_code                   varchar(24),
  CONSTRAINT pk_opt2_fee_ext PRIMARY KEY (big_id)
);

-- 5.3 入口站流水扩展（7 列）
CREATE TABLE ods_lwzxsfsj_fee_station_enter_01_ext_opt2 (
  big_id                bigint NOT NULL,
  card_id               varchar(20),
  electrical_percentage smallint,
  special_type          smallint,
  tac                   varchar(8),
  vcount                smallint,
  vehicle_sign          varchar(4),
  vehicle_sign_id       varchar(37),
  CONSTRAINT pk_opt2_enter_ext PRIMARY KEY (big_id)
);

-- 5.4 出口站流水扩展（21 列）
CREATE TABLE ods_lwzxsfsj_fee_station_exit_01_ext_opt2 (
  big_id                    bigint NOT NULL,
  actual_fee_class          smallint,
  electrical_percentage     smallint,
  en_vehicle_class          smallint,
  fee_board_play            smallint,
  identification            smallint,
  media_no                  varchar(16),
  no_card_count             smallint,
  obu_sign                  smallint,
  obu_total_amount          integer,
  obu_total_discount_amount integer,
  pay_card_id               varchar(16),
  pay_type                  smallint,
  prov_fee                  integer,
  short_fee                 integer,
  short_fee_mileage         integer,
  spc_rate_version          varchar(11),
  special_type              smallint,
  split_province            jsonb,
  tac                       varchar(8),
  vehicle_sign              varchar(4),
  vehicle_sign_id           varchar(37),
  CONSTRAINT pk_opt2_exit_ext PRIMARY KEY (big_id)
);

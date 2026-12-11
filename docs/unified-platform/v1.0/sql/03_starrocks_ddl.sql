-- =============================================================================
-- 江西省高速一体化监控平台 · StarRocks 服务层 DDL
-- 版本：v1.2  日期：2026-12-11
-- 适用：StarRocks 3.3+（存算一体，3 FE + 8~10 BE）
-- v1.2 变更（对抗性审核 Round3 表决通过，见 reviews/v1.2-adversarial/r3/表决结果.md）：
--   A2/C-042  分区列必须包含在 Key/主键列中（违反则 CREATE TABLE 报错）；
--             business_date 置于 Key 首列（前缀不损时间剪枝），PK 补 event_time 保日内剪枝。
--   A2/C-053  明细/轨迹表统一 PRIMARY 模型（支持 upsert + tombstone）；
--             仅轨迹点表保留 DUPLICATE（append-only，去重走视图）。
--   A2/C-002  保留期与文档对齐：明细 -90、5m 聚合 -7（03 §5.5 L636）、1h/1d/ads -400（13 个月）。
--   A2/C-054  轨迹表 cid 沿用现网规则（md5(车牌+首点)）保证兼容；新增 trip_id/legacy_cid 双字段，
--             firstPointUuid 以首次入库值为准，迟到前插不回写 cid。
--   B1        全表层分桶减半（tablet 预算重算见 03 §5.5：≈6 万 primary / ≈2.2 万 tablet/BE @8BE；
--             M2 压测不达标触发 +2 BE）。
--   A2/C-048  补齐 6 张 Gold + 6 张常用 dim + 3 张稽核表；其余 dim 按 03 §4.5 清单同模板生成。
--   A2/R2     v_capture_all 改显式列清单，两分支均带时间界（消除 90–395 天双算）。
-- 保留期单一事实源：lake.retention.config（Git 托管），本文件 start 值由配置渲染，禁止手写改动。
-- =============================================================================

CREATE DATABASE IF NOT EXISTS lake;

-- -----------------------------------------------------------------------------
-- 0. 保留期配置表（单一事实源；DDL 渲染与 CI 对拍的基准）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.retention_config (
  layer          VARCHAR(32)  NOT NULL COMMENT 'detail/agg_5m/agg_1h/agg_1d/ads/audit/bronze/silver/gold',
  retention_days INT          NOT NULL,
  unit           VARCHAR(8)   NOT NULL DEFAULT 'DAY',
  owner          VARCHAR(32),
  approved_by    VARCHAR(32),
  updated_at     DATETIME(3)
)
PRIMARY KEY (layer)
DISTRIBUTED BY HASH (layer) BUCKETS 1
PROPERTIES ("replication_num" = "3");

INSERT INTO lake.retention_config (layer, retention_days, unit, owner) VALUES
  ('detail',   90,  'DAY', 'serving'),
  ('agg_5m',    7,  'DAY', 'serving'),
  ('agg_1h',  397,  'DAY', 'serving'),
  ('agg_1d',  400,  'DAY', 'serving'),
  ('ads',     400,  'DAY', 'serving'),
  ('audit',   400,  'DAY', 'audit');

-- -----------------------------------------------------------------------------
-- 1. 明细：统一抓拍事件（门架/收费站/省界/服务区）
--    PRIMARY 模型：Flink serving-sink 幂等 upsert；修订/删除走 tombstone（is_deleted=true）。
--    business_date 是主键列且不可更新：跨日修订 = 旧行 tombstone + 新分区重插（02 §9.3）。
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dwd_capture_event (
  business_date     DATE         NOT NULL COMMENT '分区列，= event_time 的 Asia/Shanghai 日期，主键列不可更新',
  event_time        DATETIME(3)  NOT NULL COMMENT '业务时间 UTC',
  event_id          VARCHAR(128) NOT NULL COMMENT '事件 ID',
  event_type        VARCHAR(32)  NOT NULL COMMENT 'GANTRY_PASS/STATION_PASS/BOUNDARY_PASS/SERVICE_AREA_PASS',
  plate_key         VARCHAR(80)  COMMENT '车牌 HMAC（plateKey，带 keyVersion）',
  plate_masked      VARCHAR(32)  COMMENT '脱敏车牌',
  plate_color_code  SMALLINT     COMMENT '车牌颜色',
  vehicle_type_code VARCHAR(16)  COMMENT '车型',
  facility_id       VARCHAR(64)  COMMENT '设施 ID',
  facility_code     VARCHAR(64)  COMMENT '设施编码',
  road_code         VARCHAR(32)  COMMENT '路线',
  section_code      VARCHAR(64)  COMMENT '路段',
  org_code          VARCHAR(32)  COMMENT '机构',
  lane_code         VARCHAR(32)  COMMENT '车道',
  travel_direction  VARCHAR(8)   COMMENT 'UP/DOWN/UNKNOWN',
  passage_direction VARCHAR(8)   COMMENT 'ENTRY/EXIT/NONE/UNKNOWN',
  longitude         DECIMAL(10,6),
  latitude          DECIMAL(10,6),
  speed_kph         DECIMAL(6,2),
  weight_kg         INT,
  fee_amount_fen    BIGINT,
  media_id          VARCHAR(64),
  quality_flags     VARCHAR(256) COMMENT 'JSON 串（Iceberg 侧为 array<string>）',
  is_deleted        BOOLEAN      DEFAULT false
)
PRIMARY KEY (business_date, event_time, event_id)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (event_id) BUCKETS 32
PROPERTIES (
  "replication_num" = "3",
  "storage_medium" = "SSD",
  "compression" = "ZSTD",
  "enable_persistent_index" = "true",
  "bloom_filter_columns" = "plate_key,facility_id",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-90",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "32",
  "dynamic_partition.create_history_partition" = "true"
);

-- -----------------------------------------------------------------------------
-- 1b. 车牌后 4 位检索表（v1.3 ADR-047）
--     背景：ES 只保留 7 天，8–90 天"包含式"模糊在 90 亿行明细上无法用 ngram 实现。
--     方案：把"后 4 位"抽成窄表，前缀索引 + 分区裁剪直接命中；命中后按 event_id 回查明细。
--     代价：约 450 GiB/副本（9 亿行 × 50 B），3 副本 1.35 TiB，已计入 08 BOM 的 sr_detail 余量。
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dwd_plate_lookup (
  plate_tail4   VARCHAR(8)   NOT NULL COMMENT '车牌后 4 位，统一大写；无牌/临牌为空串',
  business_date DATE         NOT NULL COMMENT '分区列',
  event_id      VARCHAR(128) NOT NULL,
  event_time    DATETIME(3)  NOT NULL,
  plate_masked  VARCHAR(32)  COMMENT '脱敏车牌，列表直接展示'
)
PRIMARY KEY (plate_tail4, business_date, event_id)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (plate_tail4) BUCKETS 16
PROPERTIES (
  "replication_num" = "3",
  "storage_medium" = "SSD",
  "compression" = "ZSTD",
  "enable_persistent_index" = "true",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-90",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "16",
  "dynamic_partition.create_history_partition" = "true"
);


CREATE INDEX idx_capture_org ON lake.dwd_capture_event (org_code) USING BITMAP;
CREATE INDEX idx_capture_facility ON lake.dwd_capture_event (facility_id) USING BITMAP;

-- -----------------------------------------------------------------------------
-- 2. 收费交易（主键模型，支持修订）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dwd_toll_transaction (
  business_date     DATE         NOT NULL,
  event_time        DATETIME(3)  NOT NULL,
  event_id          VARCHAR(128) NOT NULL,
  plate_key         VARCHAR(80),
  plate_masked      VARCHAR(32),
  vehicle_class     SMALLINT,
  vehicle_type_code VARCHAR(16),
  entry_station_id  VARCHAR(64),
  exit_station_id   VARCHAR(64),
  entry_time        DATETIME(3),
  exit_time         DATETIME(3),
  fee_amount_fen    BIGINT,
  transaction_type  VARCHAR(16),
  payment_type      VARCHAR(16),
  road_code         VARCHAR(32),
  section_code      VARCHAR(64),
  org_code          VARCHAR(32),
  quality_flags     VARCHAR(256),
  is_deleted        BOOLEAN DEFAULT false
)
PRIMARY KEY (business_date, event_time, event_id)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (event_id) BUCKETS 16
PROPERTIES (
  "replication_num" = "3",
  "storage_medium" = "SSD",
  "compression" = "ZSTD",
  "enable_persistent_index" = "true",
  "bloom_filter_columns" = "plate_key,exit_station_id",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-90",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "16"
);

-- -----------------------------------------------------------------------------
-- 3. 轨迹与轨迹点
--    cid：沿用现网 md5(车牌+首点)，兼容现网接口与存量回灌（12 §6.3）；
--    trip_id：规范键 hash(plate_key, entry_time)，稽核/指标去重用；
--    legacy_cid 保留现网原值用于双读对账；firstPointUuid 首次入库即固化。
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dwd_vehicle_trajectory (
  business_date      DATE         NOT NULL COMMENT '= enter_time 的 Asia/Shanghai 日期（03 §8）',
  enter_time         DATETIME(3)  NOT NULL,
  cid                VARCHAR(64)  NOT NULL COMMENT '现网规则 md5(normalizedPlate+firstPointUuid)，首插固化',
  trip_id            VARCHAR(64)  NOT NULL COMMENT '规范键 hash(plate_key, entry_time)',
  legacy_cid         VARCHAR(64)  COMMENT '现网原 cid（双读对账）',
  plate_key          VARCHAR(80),
  plate_masked       VARCHAR(32),
  exit_time          DATETIME(3),
  enter_station_id   VARCHAR(64),
  exit_station_id    VARCHAR(64),
  point_count        INT,
  completion_status  VARCHAR(16),
  route_scope        VARCHAR(16),
  trajectory_version INT,
  algorithm_version  VARCHAR(32),
  org_code           VARCHAR(32),
  is_deleted         BOOLEAN DEFAULT false
)
PRIMARY KEY (business_date, enter_time, cid)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (cid) BUCKETS 16
PROPERTIES (
  "replication_num" = "3",
  "storage_medium" = "SSD",
  "compression" = "ZSTD",
  "enable_persistent_index" = "true",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-90",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "16"
);

CREATE TABLE IF NOT EXISTS lake.dwd_trajectory_point (
  business_date   DATE         NOT NULL,
  point_time      DATETIME(3)  NOT NULL,
  point_uuid      VARCHAR(64)  NOT NULL,
  cid             VARCHAR(64)  NOT NULL,
  lon             DECIMAL(10,6),
  lat             DECIMAL(10,6),
  facility_id     VARCHAR(64),
  point_type      VARCHAR(16),
  speed_kph       DECIMAL(6,2),
  source_event_id VARCHAR(128)
)
DUPLICATE KEY (business_date, cid, point_time, point_uuid)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (cid) BUCKETS 32
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-90",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "32"
);

-- -----------------------------------------------------------------------------
-- 4. 指标表（5m 保留 7 天；13 个月趋势由 1h/1d 表承载，03 §5.5）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dws_gantry_traffic_5m (
  window_start      DATETIME(3) NOT NULL,
  window_end        DATETIME(3) NOT NULL,
  business_date     DATE        NOT NULL,
  gantry_id         VARCHAR(64) NOT NULL,
  gantry_code       VARCHAR(64),
  road_code         VARCHAR(32),
  section_code      VARCHAR(64),
  org_code          VARCHAR(32),
  travel_direction  VARCHAR(8)  NOT NULL,
  capture_cnt       BIGINT SUM,
  vehicle_cnt       BIGINT SUM,
  heavy_cnt         BIGINT SUM,
  valid_cnt         BIGINT SUM,
  computed_at       DATETIME(3) REPLACE,
  algorithm_version VARCHAR(32) REPLACE,
  is_streaming      BOOLEAN REPLACE
)
AGGREGATE KEY (window_start, window_end, business_date, gantry_id, gantry_code, road_code, section_code, org_code, travel_direction)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (gantry_id) BUCKETS 16
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-7",
  "dynamic_partition.end" = "1",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "16"
);

CREATE TABLE IF NOT EXISTS lake.dws_station_traffic_5m (
  window_start      DATETIME(3) NOT NULL,
  window_end        DATETIME(3) NOT NULL,
  business_date     DATE        NOT NULL,
  station_id        VARCHAR(64) NOT NULL,
  station_code      VARCHAR(64),
  road_code         VARCHAR(32),
  section_code      VARCHAR(64),
  org_code          VARCHAR(32),
  passage_direction VARCHAR(8)  NOT NULL,
  capture_cnt       BIGINT SUM,
  vehicle_cnt       BIGINT SUM,
  etc_cnt           BIGINT SUM,
  mtc_cnt           BIGINT SUM,
  computed_at       DATETIME(3) REPLACE,
  algorithm_version VARCHAR(32) REPLACE,
  is_streaming      BOOLEAN REPLACE
)
AGGREGATE KEY (window_start, window_end, business_date, station_id, station_code, road_code, section_code, org_code, passage_direction)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (station_id) BUCKETS 8
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-7",
  "dynamic_partition.end" = "1",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "8"
);

-- 1h 聚合：13 个月趋势承载表（C-048 补建，B1 方案乙）
CREATE TABLE IF NOT EXISTS lake.dws_gantry_traffic_1h (
  window_start      DATETIME(3) NOT NULL,
  business_date     DATE        NOT NULL,
  gantry_id         VARCHAR(64) NOT NULL,
  org_code          VARCHAR(32),
  travel_direction  VARCHAR(8)  NOT NULL,
  capture_cnt       BIGINT SUM,
  vehicle_cnt       BIGINT SUM,
  heavy_cnt         BIGINT SUM,
  computed_at       DATETIME(3) REPLACE
)
AGGREGATE KEY (window_start, business_date, gantry_id, org_code, travel_direction)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (gantry_id) BUCKETS 8
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-397",
  "dynamic_partition.end" = "1",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "8"
);

CREATE TABLE IF NOT EXISTS lake.dws_station_traffic_1h (
  window_start      DATETIME(3) NOT NULL,
  business_date     DATE        NOT NULL,
  station_id        VARCHAR(64) NOT NULL,
  org_code          VARCHAR(32),
  passage_direction VARCHAR(8)  NOT NULL,
  capture_cnt       BIGINT SUM,
  vehicle_cnt       BIGINT SUM,
  computed_at       DATETIME(3) REPLACE
)
AGGREGATE KEY (window_start, business_date, station_id, org_code, passage_direction)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (station_id) BUCKETS 8
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-397",
  "dynamic_partition.end" = "1",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "8"
);

CREATE TABLE IF NOT EXISTS lake.dws_toll_fee_1d (
  business_date     DATE        NOT NULL,
  station_id        VARCHAR(64) NOT NULL,
  org_code          VARCHAR(32) NOT NULL,
  road_code         VARCHAR(32),
  fee_fen           BIGINT SUM,
  reversal_fen      BIGINT SUM,
  transaction_cnt   BIGINT SUM,
  vehicle_cnt       BIGINT SUM,
  etc_fee_fen       BIGINT SUM,
  mtc_fee_fen       BIGINT SUM,
  computed_at       DATETIME(3) REPLACE,
  algorithm_version VARCHAR(32) REPLACE
)
AGGREGATE KEY (business_date, station_id, org_code, road_code)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (station_id) BUCKETS 8
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-400",
  "dynamic_partition.end" = "1",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "8"
);

-- 补齐 03 §4.4 承诺的其余 6 张 Gold（C-048；4 个 metric 枚举依赖）
CREATE TABLE IF NOT EXISTS lake.dws_section_traffic_1h (
  window_start DATETIME(3) NOT NULL,
  business_date DATE NOT NULL,
  section_code VARCHAR(64) NOT NULL,
  road_code VARCHAR(32),
  org_code VARCHAR(32),
  travel_direction VARCHAR(8) NOT NULL,
  capture_cnt BIGINT SUM,
  vehicle_cnt BIGINT SUM,
  computed_at DATETIME(3) REPLACE
)
AGGREGATE KEY (window_start, business_date, section_code, road_code, org_code, travel_direction)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (section_code) BUCKETS 8
PROPERTIES ("replication_num"="3","compression"="ZSTD","dynamic_partition.enable"="true",
  "dynamic_partition.time_unit"="DAY","dynamic_partition.start"="-397","dynamic_partition.end"="1",
  "dynamic_partition.prefix"="p","dynamic_partition.buckets"="8");

CREATE TABLE IF NOT EXISTS lake.dws_boundary_traffic_1d (
  business_date DATE NOT NULL,
  boundary_id VARCHAR(64) NOT NULL,
  direction VARCHAR(8) NOT NULL,
  in_cnt BIGINT SUM,
  out_cnt BIGINT SUM,
  vehicle_cnt BIGINT SUM,
  computed_at DATETIME(3) REPLACE
)
AGGREGATE KEY (business_date, boundary_id, direction)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (boundary_id) BUCKETS 8
PROPERTIES ("replication_num"="3","compression"="ZSTD","dynamic_partition.enable"="true",
  "dynamic_partition.time_unit"="DAY","dynamic_partition.start"="-400","dynamic_partition.end"="1",
  "dynamic_partition.prefix"="p","dynamic_partition.buckets"="8");

CREATE TABLE IF NOT EXISTS lake.dws_service_area_traffic_1h (
  window_start DATETIME(3) NOT NULL,
  business_date DATE NOT NULL,
  service_area_id VARCHAR(64) NOT NULL,
  passage_direction VARCHAR(8) NOT NULL,
  in_cnt BIGINT SUM,
  out_cnt BIGINT SUM,
  confidence VARCHAR(16),
  computed_at DATETIME(3) REPLACE
)
AGGREGATE KEY (window_start, business_date, service_area_id, passage_direction)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (service_area_id) BUCKETS 8
PROPERTIES ("replication_num"="3","compression"="ZSTD","dynamic_partition.enable"="true",
  "dynamic_partition.time_unit"="DAY","dynamic_partition.start"="-397","dynamic_partition.end"="1",
  "dynamic_partition.prefix"="p","dynamic_partition.buckets"="8");

CREATE TABLE IF NOT EXISTS lake.dws_equipment_availability_1d (
  business_date DATE NOT NULL,
  facility_id VARCHAR(64) NOT NULL,
  facility_type VARCHAR(16) NOT NULL,
  online_minutes INT SUM,
  total_minutes INT SUM,
  fault_cnt INT SUM,
  computed_at DATETIME(3) REPLACE
)
AGGREGATE KEY (business_date, facility_id, facility_type)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (facility_id) BUCKETS 8
PROPERTIES ("replication_num"="3","compression"="ZSTD","dynamic_partition.enable"="true",
  "dynamic_partition.time_unit"="DAY","dynamic_partition.start"="-400","dynamic_partition.end"="1",
  "dynamic_partition.prefix"="p","dynamic_partition.buckets"="8");

CREATE TABLE IF NOT EXISTS lake.dws_incident_1d (
  business_date DATE NOT NULL,
  road_code VARCHAR(32) NOT NULL,
  incident_type VARCHAR(16) NOT NULL,
  incident_cnt INT SUM,
  rescue_cnt INT SUM,
  avg_handle_minutes INT SUM,
  computed_at DATETIME(3) REPLACE
)
AGGREGATE KEY (business_date, road_code, incident_type)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (road_code) BUCKETS 4
PROPERTIES ("replication_num"="3","compression"="ZSTD","dynamic_partition.enable"="true",
  "dynamic_partition.time_unit"="DAY","dynamic_partition.start"="-400","dynamic_partition.end"="1",
  "dynamic_partition.prefix"="p","dynamic_partition.buckets"="4");

CREATE TABLE IF NOT EXISTS lake.dws_trajectory_1d (
  business_date DATE NOT NULL,
  org_code VARCHAR(32) NOT NULL,
  trip_cnt BIGINT SUM,
  complete_cnt BIGINT SUM,
  avg_duration_seconds INT SUM,
  computed_at DATETIME(3) REPLACE
)
AGGREGATE KEY (business_date, org_code)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (org_code) BUCKETS 4
PROPERTIES ("replication_num"="3","compression"="ZSTD","dynamic_partition.enable"="true",
  "dynamic_partition.time_unit"="DAY","dynamic_partition.start"="-400","dynamic_partition.end"="1",
  "dynamic_partition.prefix"="p","dynamic_partition.buckets"="4");

-- -----------------------------------------------------------------------------
-- 5. 门户指标读模型
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.ads_portal_metric (
  metric_id     VARCHAR(64) NOT NULL,
  dim_key       VARCHAR(128) NOT NULL,
  window_start  DATETIME(3) NOT NULL,
  window_type   VARCHAR(8)  NOT NULL COMMENT '5m/1h/1d',
  metric_value  DECIMAL(20,4),
  extra         VARCHAR(512),
  as_of         DATETIME(3),
  is_approx     BOOLEAN DEFAULT false
)
PRIMARY KEY (metric_id, dim_key, window_start, window_type)
PARTITION BY RANGE (window_start) ()
DISTRIBUTED BY HASH (dim_key) BUCKETS 8
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-400",
  "dynamic_partition.end" = "1",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "8"
);

-- -----------------------------------------------------------------------------
-- 6. 常用维度表（C-048：先补 6 张被 Flink 广播/行级权限引用的；
--    其余 dim 按 03 §4.5 清单以同模板生成）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dim_user_org (
  user_key      VARCHAR(64) NOT NULL,
  org_code      VARCHAR(32) NOT NULL,
  org_name      VARCHAR(128),
  org_level     VARCHAR(16),
  valid_from    DATE NOT NULL,
  valid_to      DATE NOT NULL DEFAULT '9999-12-31',
  is_current    BOOLEAN DEFAULT true
)
PRIMARY KEY (user_key, org_code)
DISTRIBUTED BY HASH (user_key) BUCKETS 4
PROPERTIES ("replication_num"="3");

CREATE TABLE IF NOT EXISTS lake.dim_gantry (
  gantry_id    VARCHAR(64) NOT NULL,
  gantry_code  VARCHAR(64),
  road_code    VARCHAR(32),
  section_code VARCHAR(64),
  org_code     VARCHAR(32),
  stake_mileage INT,
  travel_direction VARCHAR(8),
  is_current   BOOLEAN DEFAULT true
)
PRIMARY KEY (gantry_id)
DISTRIBUTED BY HASH (gantry_id) BUCKETS 4
PROPERTIES ("replication_num"="3");

CREATE TABLE IF NOT EXISTS lake.dim_station (
  station_id   VARCHAR(64) NOT NULL,
  station_code VARCHAR(64),
  road_code    VARCHAR(32),
  org_code     VARCHAR(32),
  station_type VARCHAR(16),
  is_current   BOOLEAN DEFAULT true
)
PRIMARY KEY (station_id)
DISTRIBUTED BY HASH (station_id) BUCKETS 4
PROPERTIES ("replication_num"="3");

CREATE TABLE IF NOT EXISTS lake.dim_road (
  road_code    VARCHAR(32) NOT NULL,
  road_name    VARCHAR(128),
  admin_region VARCHAR(32),
  mileage_km   DECIMAL(8,1),
  is_current   BOOLEAN DEFAULT true
)
PRIMARY KEY (road_code)
DISTRIBUTED BY HASH (road_code) BUCKETS 1
PROPERTIES ("replication_num"="3");

CREATE TABLE IF NOT EXISTS lake.dim_org (
  org_code  VARCHAR(32) NOT NULL,
  org_name  VARCHAR(128),
  parent_code VARCHAR(32),
  org_level VARCHAR(16),
  is_current BOOLEAN DEFAULT true
)
PRIMARY KEY (org_code)
DISTRIBUTED BY HASH (org_code) BUCKETS 1
PROPERTIES ("replication_num"="3");

CREATE TABLE IF NOT EXISTS lake.dim_vehicle_type (
  type_code   VARCHAR(16) NOT NULL,
  type_name   VARCHAR(64),
  axle_cnt    INT,
  is_current  BOOLEAN DEFAULT true
)
PRIMARY KEY (type_code)
DISTRIBUTED BY HASH (type_code) BUCKETS 1
PROPERTIES ("replication_num"="3");

-- -----------------------------------------------------------------------------
-- 7. 稽核表（ADR-032 一等场景；分区列入主键 + 动态分区，修复 C-056/C-042）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dws_audit_trip (
  business_date DATE         NOT NULL,
  entry_time    DATETIME(3)  NOT NULL,
  trip_id       VARCHAR(64)  NOT NULL,
  cid           VARCHAR(64)  NOT NULL,
  plate_key     VARCHAR(80),
  rule_set      VARCHAR(64)  NOT NULL,
  risk_score    DECIMAL(6,3),
  hit_rules     INT,
  org_code      VARCHAR(32)
)
PRIMARY KEY (business_date, entry_time, trip_id, cid)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (trip_id) BUCKETS 8
PROPERTIES ("replication_num"="3","compression"="ZSTD","enable_persistent_index"="true",
  "dynamic_partition.enable"="true","dynamic_partition.time_unit"="DAY",
  "dynamic_partition.start"="-400","dynamic_partition.end"="3",
  "dynamic_partition.prefix"="p","dynamic_partition.buckets"="8");

CREATE TABLE IF NOT EXISTS lake.dws_audit_suspicion (
  business_date DATE        NOT NULL,
  hit_time      DATETIME(3) NOT NULL,
  clue_id       VARCHAR(64) NOT NULL,
  trip_id       VARCHAR(64) NOT NULL,
  rule_code     VARCHAR(32) NOT NULL,
  status        VARCHAR(16) COMMENT 'OPEN/CONFIRMED/REJECTED/CLOSED',
  evidence_cnt  INT,
  owner_org     VARCHAR(32)
)
PRIMARY KEY (business_date, hit_time, clue_id, trip_id)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (clue_id) BUCKETS 8
PROPERTIES ("replication_num"="3","compression"="ZSTD","enable_persistent_index"="true",
  "dynamic_partition.enable"="true","dynamic_partition.time_unit"="DAY",
  "dynamic_partition.start"="-400","dynamic_partition.end"="3",
  "dynamic_partition.prefix"="p","dynamic_partition.buckets"="8");

CREATE TABLE IF NOT EXISTS lake.dws_audit_evidence (
  evidence_id  VARCHAR(64) NOT NULL,
  clue_id      VARCHAR(64) NOT NULL,
  media_id     VARCHAR(64) NOT NULL,
  media_role   VARCHAR(16),
  captured_at  DATETIME(3),
  checksum     VARCHAR(64) COMMENT 'sha256(对象内容)，WORM 证据对账'
)
PRIMARY KEY (evidence_id)
DISTRIBUTED BY HASH (evidence_id) BUCKETS 8
PROPERTIES ("replication_num"="3","enable_persistent_index"="true");

-- -----------------------------------------------------------------------------
-- 8. 物化视图（语义：仅覆盖本地 5m 表窗口 = 7 天，实时层专用；
--    13 个月趋势一律读 1h/1d 表或 Gold 层，MV 不做长期趋势源）
-- -----------------------------------------------------------------------------
CREATE MATERIALIZED VIEW IF NOT EXISTS lake.mv_gantry_hourly
DISTRIBUTED BY HASH (gantry_id) BUCKETS 16
REFRESH ASYNC EVERY (INTERVAL 5 MINUTE)
AS
SELECT date_trunc('hour', window_start) AS hour_start,
       gantry_id, org_code, travel_direction,
       sum(capture_cnt) AS capture_cnt,
       sum(vehicle_cnt) AS vehicle_cnt,
       sum(heavy_cnt)   AS heavy_cnt
FROM lake.dws_gantry_traffic_5m
GROUP BY 1, 2, 3, 4;

CREATE MATERIALIZED VIEW IF NOT EXISTS lake.mv_station_daily
DISTRIBUTED BY HASH (station_id) BUCKETS 8
REFRESH ASYNC EVERY (INTERVAL 10 MINUTE)
AS
SELECT business_date, station_id, org_code, passage_direction,
       sum(capture_cnt) AS capture_cnt,
       sum(vehicle_cnt) AS vehicle_cnt
FROM lake.dws_station_traffic_5m
GROUP BY 1, 2, 3, 4;

CREATE MATERIALIZED VIEW IF NOT EXISTS lake.mv_org_daily_fee
DISTRIBUTED BY HASH (org_code) BUCKETS 4
REFRESH ASYNC EVERY (INTERVAL 10 MINUTE)
AS
SELECT business_date, org_code,
       sum(fee_fen) AS fee_fen,
       sum(transaction_cnt) AS transaction_cnt
FROM lake.dws_toll_fee_1d
GROUP BY 1, 2;

-- -----------------------------------------------------------------------------
-- 9. 行级权限（示例）
-- -----------------------------------------------------------------------------
-- CREATE ROLE lake_analyst;
-- GRANT SELECT ON ALL TABLES IN DATABASE lake TO ROLE lake_analyst;
-- CREATE ROW POLICY IF NOT EXISTS rp_capture_org ON lake.dwd_capture_event
--   AS PERMISSIVE FOR SELECT TO ROLE lake_analyst
--   USING (org_code IN (SELECT org_code FROM lake.dim_user_org WHERE user_key = current_user()));

-- -----------------------------------------------------------------------------
-- 10. Iceberg 外部 Catalog（冷查询/回填）
-- -----------------------------------------------------------------------------
CREATE EXTERNAL CATALOG IF NOT EXISTS iceberg_lh
PROPERTIES (
  "type" = "iceberg",
  "iceberg.catalog.type" = "rest",
  "iceberg.catalog.uri" = "http://iceberg-rest:8181",
  "iceberg.catalog.warehouse" = "obs://jx-lh-iceberg/warehouse",
  "aws.s3.endpoint" = "https://obs.cn-east-3.myhuaweicloud.com",
  "aws.s3.access_key" = "${OBS_AK}",
  "aws.s3.secret_key" = "${OBS_SK}",
  "aws.s3.path-style-access" = "true"
);

-- -----------------------------------------------------------------------------
-- 11. 冷热联合视图（v1.2 修复 C-002/R2-007：显式列清单 + 两分支均有时间界，
--     消除 90 天窗口双算；quality_flags 类型统一为 VARCHAR）
-- 保留期谓词由 lake.retention_config 渲染（detail=90），禁止手写改动。
-- -----------------------------------------------------------------------------
CREATE VIEW IF NOT EXISTS lake.v_capture_all AS
-- 热分支：StarRocks 本地 90 天明细（四类抓拍已统一入 dwd_capture_event）
-- v1.3 修复 D-04：冷分支补全 4 类抓拍 + 双侧时间界；weight/fee 仅热窗口有，冷分支置 NULL
SELECT
       business_date, event_time, event_id, event_type, plate_key, plate_masked, plate_color_code,
       vehicle_type_code, facility_id, facility_code, road_code, section_code, org_code, lane_code,
       travel_direction, passage_direction, longitude, latitude, speed_kph, media_id,
       quality_flags, is_deleted, weight_kg, fee_amount_fen
FROM lake.dwd_capture_event
WHERE business_date >= date_sub(current_date(), 90)
  AND business_date <  current_date()
UNION ALL
-- 冷分支：GANTRY_PASS
SELECT
       business_date, event_time, event_id, 'GANTRY_PASS' AS event_type, plate_key, plate_masked,
       plate_color_code, vehicle_type_code, facility_id, facility_code, road_code, section_code,
       org_code, lane_code, travel_direction, passage_direction, longitude, latitude, speed_kph,
       media_id, quality_flags, is_deleted, CAST(NULL AS DECIMAL(6,2)) AS weight_kg,
       CAST(NULL AS BIGINT) AS fee_amount_fen
FROM iceberg_lh.lh_silver.dwd_gantry_capture
WHERE business_date <  date_sub(current_date(), 90)
  AND business_date >= date_sub(current_date(), 1095)
UNION ALL
-- 冷分支：STATION_PASS
SELECT
       business_date, event_time, event_id, 'STATION_PASS' AS event_type, plate_key, plate_masked,
       plate_color_code, vehicle_type_code, facility_id, facility_code, road_code, section_code,
       org_code, lane_code, travel_direction, passage_direction, longitude, latitude, speed_kph,
       media_id, quality_flags, is_deleted, CAST(NULL AS DECIMAL(6,2)) AS weight_kg,
       CAST(NULL AS BIGINT) AS fee_amount_fen
FROM iceberg_lh.lh_silver.dwd_station_capture
WHERE business_date <  date_sub(current_date(), 90)
  AND business_date >= date_sub(current_date(), 1095)
UNION ALL
-- 冷分支：BOUNDARY_PASS
SELECT
       business_date, event_time, event_id, 'BOUNDARY_PASS' AS event_type, plate_key, plate_masked,
       plate_color_code, vehicle_type_code, facility_id, facility_code, road_code, section_code,
       org_code, lane_code, travel_direction, passage_direction, longitude, latitude, speed_kph,
       media_id, quality_flags, is_deleted, CAST(NULL AS DECIMAL(6,2)) AS weight_kg,
       CAST(NULL AS BIGINT) AS fee_amount_fen
FROM iceberg_lh.lh_silver.dwd_boundary_capture
WHERE business_date <  date_sub(current_date(), 90)
  AND business_date >= date_sub(current_date(), 1095)
UNION ALL
-- 冷分支：SERVICE_AREA_PASS
SELECT
       business_date, event_time, event_id, 'SERVICE_AREA_PASS' AS event_type, plate_key,
       plate_masked, plate_color_code, vehicle_type_code, facility_id, facility_code, road_code,
       section_code, org_code, lane_code, travel_direction, passage_direction, longitude, latitude,
       speed_kph, media_id, quality_flags, is_deleted, CAST(NULL AS DECIMAL(6,2)) AS weight_kg,
       CAST(NULL AS BIGINT) AS fee_amount_fen
FROM iceberg_lh.lh_silver.dwd_service_area_capture
WHERE business_date <  date_sub(current_date(), 90)
  AND business_date >= date_sub(current_date(), 1095);

-- -----------------------------------------------------------------------------
-- 12. 常用查询验证
-- -----------------------------------------------------------------------------
-- 分区对拍（CI 断言：SHOW PARTITIONS 范围 == retention_config）
-- SHOW PARTITIONS FROM lake.dwd_capture_event;
-- EXPLAIN SELECT gantry_id, sum(capture_cnt) FROM lake.dws_gantry_traffic_1h
-- WHERE window_start >= '2026-12-11 00:00:00' GROUP BY gantry_id;

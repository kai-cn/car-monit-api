-- =============================================================================
-- 江西省高速一体化监控平台 · StarRocks 服务层 DDL
-- 版本：v1.1  日期：2026-12-10
-- 适用：StarRocks 3.2+（存算一体，3 FE + 8 BE）
-- 说明：
--   1. 明细保留 90 天、聚合保留 13 个月，按日动态分区（ADR-024）。
--   2. 事实表用 DUPLICATE/PRIMARY 模型；指标表用 AGGREGATE/PRIMARY。
--   3. 所有表 3 副本、ZSTD、SSD。
-- =============================================================================

CREATE DATABASE IF NOT EXISTS lake;

-- -----------------------------------------------------------------------------
-- 1. 明细：统一抓拍事件（门架/收费站/省界/服务区）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dwd_capture_event (
  event_type        VARCHAR(32)  NOT NULL COMMENT 'GANTRY_PASS/STATION_PASS/BOUNDARY_PASS/SERVICE_AREA_PASS',
  event_time        DATETIME(3)  NOT NULL COMMENT '业务时间 UTC',
  event_id          VARCHAR(128) NOT NULL COMMENT '事件 ID',
  business_date     DATE         NOT NULL COMMENT '业务日期',
  plate_key         VARCHAR(80)  COMMENT '车牌 HMAC',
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
  quality_flags     VARCHAR(256),
  is_deleted        BOOLEAN      DEFAULT false
)
DUPLICATE KEY (event_type, event_time, event_id)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (event_id) BUCKETS 64
PROPERTIES (
  "replication_num" = "3",
  "storage_medium" = "SSD",
  "compression" = "ZSTD",
  "enable_persistent_index" = "true",
  "bloom_filter_columns" = "plate_key,facility_id",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-395",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "64",
  "dynamic_partition.create_history_partition" = "true"
);

CREATE INDEX idx_capture_org ON lake.dwd_capture_event (org_code) USING BITMAP;
CREATE INDEX idx_capture_facility ON lake.dwd_capture_event (facility_id) USING BITMAP;

-- -----------------------------------------------------------------------------
-- 2. 收费交易（主键模型，支持修订）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dwd_toll_transaction (
  event_id          VARCHAR(128) NOT NULL,
  event_time        DATETIME(3)  NOT NULL,
  business_date     DATE         NOT NULL,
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
PRIMARY KEY (event_id)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (event_id) BUCKETS 32
PROPERTIES (
  "replication_num" = "3",
  "storage_medium" = "SSD",
  "compression" = "ZSTD",
  "enable_persistent_index" = "true",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-395",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "32"
);

-- -----------------------------------------------------------------------------
-- 3. 轨迹与轨迹点
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lake.dwd_vehicle_trajectory (
  cid                VARCHAR(64) NOT NULL,
  plate_key          VARCHAR(80),
  plate_masked       VARCHAR(32),
  enter_time         DATETIME(3),
  exit_time          DATETIME(3),
  enter_station_id   VARCHAR(64),
  exit_station_id    VARCHAR(64),
  point_count        INT,
  completion_status  VARCHAR(16),
  route_scope        VARCHAR(16),
  trajectory_version INT,
  algorithm_version  VARCHAR(32),
  org_code           VARCHAR(32),
  business_date      DATE NOT NULL,
  is_deleted         BOOLEAN DEFAULT false
)
PRIMARY KEY (cid)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (cid) BUCKETS 32
PROPERTIES (
  "replication_num" = "3",
  "storage_medium" = "SSD",
  "compression" = "ZSTD",
  "enable_persistent_index" = "true",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-395",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "32"
);

CREATE TABLE IF NOT EXISTS lake.dwd_trajectory_point (
  cid             VARCHAR(64) NOT NULL,
  point_time      DATETIME(3) NOT NULL,
  point_uuid      VARCHAR(64) NOT NULL,
  lon             DECIMAL(10,6),
  lat             DECIMAL(10,6),
  facility_id     VARCHAR(64),
  point_type      VARCHAR(16),
  speed_kph       DECIMAL(6,2),
  source_event_id VARCHAR(128),
  business_date   DATE NOT NULL
)
DUPLICATE KEY (cid, point_time, point_uuid)
PARTITION BY RANGE (business_date) ()
DISTRIBUTED BY HASH (cid) BUCKETS 64
PROPERTIES (
  "replication_num" = "3",
  "storage_medium" = "SSD",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-395",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "64"
);

-- -----------------------------------------------------------------------------
-- 4. 指标表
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
DISTRIBUTED BY HASH (gantry_id) BUCKETS 32
PROPERTIES (
  "replication_num" = "3",
  "storage_medium" = "SSD",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-400",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "32"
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
DISTRIBUTED BY HASH (station_id) BUCKETS 16
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-400",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "16"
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
DISTRIBUTED BY HASH (station_id) BUCKETS 16
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-400",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "16"
);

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
DISTRIBUTED BY HASH (dim_key) BUCKETS 16
PROPERTIES (
  "replication_num" = "3",
  "compression" = "ZSTD",
  "dynamic_partition.enable" = "true",
  "dynamic_partition.time_unit" = "DAY",
  "dynamic_partition.start" = "-400",
  "dynamic_partition.end" = "3",
  "dynamic_partition.prefix" = "p",
  "dynamic_partition.buckets" = "16"
);

-- -----------------------------------------------------------------------------
-- 6. 物化视图
-- -----------------------------------------------------------------------------
CREATE MATERIALIZED VIEW IF NOT EXISTS lake.mv_gantry_hourly
DISTRIBUTED BY HASH (gantry_id) BUCKETS 32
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
DISTRIBUTED BY HASH (station_id) BUCKETS 16
REFRESH ASYNC EVERY (INTERVAL 10 MINUTE)
AS
SELECT business_date, station_id, org_code, passage_direction,
       sum(capture_cnt) AS capture_cnt,
       sum(vehicle_cnt) AS vehicle_cnt
FROM lake.dws_station_traffic_5m
GROUP BY 1, 2, 3, 4;

CREATE MATERIALIZED VIEW IF NOT EXISTS lake.mv_org_daily_fee
DISTRIBUTED BY HASH (org_code) BUCKETS 8
REFRESH ASYNC EVERY (INTERVAL 10 MINUTE)
AS
SELECT business_date, org_code,
       sum(fee_fen) AS fee_fen,
       sum(transaction_cnt) AS transaction_cnt
FROM lake.dws_toll_fee_1d
GROUP BY 1, 2;

-- -----------------------------------------------------------------------------
-- 7. 行级权限（示例）
-- -----------------------------------------------------------------------------
-- CREATE ROLE lake_analyst;
-- GRANT SELECT ON ALL TABLES IN DATABASE lake TO ROLE lake_analyst;
-- CREATE ROW POLICY IF NOT EXISTS rp_capture_org ON lake.dwd_capture_event
--   AS PERMISSIVE FOR SELECT TO ROLE lake_analyst
--   USING (org_code IN (SELECT org_code FROM lake.dim_user_org WHERE user = current_user()));

-- -----------------------------------------------------------------------------
-- 8. Iceberg 外部 Catalog（冷查询/回填）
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

-- 冷热联合视图：90 天内走本地，超过走 Iceberg
CREATE VIEW IF NOT EXISTS lake.v_capture_all AS
SELECT * FROM lake.dwd_capture_event
UNION ALL
SELECT * FROM iceberg_lh.lh_silver.dwd_gantry_capture
WHERE business_date < date_sub(current_date(), 90);

-- -----------------------------------------------------------------------------
-- 9. 常用查询验证
-- -----------------------------------------------------------------------------
-- EXPLAIN SELECT gantry_id, sum(capture_cnt) FROM lake.dws_gantry_traffic_5m
-- WHERE window_start >= '2026-12-11 00:00:00' GROUP BY gantry_id;

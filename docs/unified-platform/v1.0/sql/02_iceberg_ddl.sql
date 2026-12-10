-- =============================================================================
-- 江西省高速一体化监控平台 · Iceberg 湖仓 DDL
-- 版本：v1.0  日期：2026-12-11
-- 引擎：Spark 3.5+ / Iceberg 1.6+（REST Catalog）
-- 说明：
--   1. 所有表使用 format-version=2、Parquet、ZSTD。
--   2. 事实表 append-only；修订用 is_current/source_version 表达。
--   3. 禁止按 plate_key 分区；高基数维度用 bucket transform。
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 0. 命名空间
-- -----------------------------------------------------------------------------
CREATE NAMESPACE IF NOT EXISTS lh_bronze COMMENT '原始归档层：Kafka 原样事件与摄取清单';
CREATE NAMESPACE IF NOT EXISTS lh_silver COMMENT '标准化明细层：8 类流水、轨迹、位置、事件';
CREATE NAMESPACE IF NOT EXISTS lh_gold   COMMENT '指标汇总层：门架/收费站/路段/省界/服务区/收费/设备/事件/轨迹';
CREATE NAMESPACE IF NOT EXISTS lh_dim    COMMENT '维度层：SCD2';
CREATE NAMESPACE IF NOT EXISTS lh_meta   COMMENT '元数据：来源/指标/质量/水位';

-- -----------------------------------------------------------------------------
-- 1. Bronze
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lh_bronze.raw_event (
  ingest_id          string        COMMENT 'xxhash64(topic,partition,offset)',
  kafka_topic        string        COMMENT '来源主题',
  kafka_partition    int           COMMENT '分区',
  kafka_offset       bigint        COMMENT '偏移',
  event_id           string        COMMENT '业务事件 ID',
  source_system      string        COMMENT '来源系统',
  source_event_type  string        COMMENT '来源事件类型',
  event_time         timestamp     COMMENT '业务时间 UTC',
  ingest_time        timestamp     COMMENT '平台接收时间',
  payload_hash       string        COMMENT '载荷 SHA-256',
  schema_ref         string        COMMENT 'Schema 引用',
  raw_json           string        COMMENT '原始载荷（服务端加密）',
  is_duplicate       boolean       COMMENT '是否重复投递',
  duplicate_of       string        COMMENT '重复的 ingest_id',
  load_date          date          COMMENT '加载日期'
)
USING iceberg
PARTITIONED BY (days(load_date))
TBLPROPERTIES (
  'format-version' = '2',
  'write.parquet.compression-codec' = 'zstd',
  'write.target-file-size-bytes' = '536870912',
  'write.distribution-mode' = 'hash',
  'write.metadata.delete-after-commit.enabled' = 'true',
  'write.metadata.previous-versions-max' = '100',
  'history.expire.max-snapshot-age-ms' = '604800000',
  'history.expire.min-snapshots-to-keep' = '10'
);

CREATE TABLE IF NOT EXISTS lh_bronze.ingest_manifest (
  manifest_id     string,
  table_name      string,
  dt              date,
  hr              int,
  file_name       string,
  row_count       bigint,
  size_bytes      bigint,
  sha256          string,
  offset_start    string,
  offset_end      string,
  producer        string,
  created_at      timestamp,
  committed_at    timestamp,
  status          string
)
USING iceberg
PARTITIONED BY (days(dt))
TBLPROPERTIES ('format-version' = '2', 'write.parquet.compression-codec' = 'zstd');

-- -----------------------------------------------------------------------------
-- 2. Silver：统一抓拍事实（8 类同构，下面给出完整门架表与差异列说明）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lh_silver.dwd_gantry_capture (
  event_id            string,
  event_type          string,
  source_system       string,
  source_event_type   string,
  source_key          string,
  source_version      string,
  operation           string,
  event_time          timestamp,
  business_date       date,
  ingest_time         timestamp,
  plate_key           string,
  plate_masked        string,
  plate_color_code    smallint,
  vehicle_type_code   string,
  facility_id         string,
  facility_code       string,
  gantry_id           string,
  road_code           string,
  section_code        string,
  org_code            string,
  lane_code           string,
  travel_direction    string,
  passage_direction   string,
  longitude           decimal(10,6),
  latitude            decimal(10,6),
  coordinate_system   string,
  pile_no             string,
  speed_kph           decimal(6,2),
  media_id            string,
  confidence          smallint,
  quality_flags       array<string>,
  dimension_version   timestamp,
  schema_version      int,
  raw_ref             string,
  is_current          boolean,
  is_deleted          boolean,
  algorithm_version   string
)
USING iceberg
PARTITIONED BY (days(business_date))
TBLPROPERTIES (
  'format-version' = '2',
  'write.parquet.compression-codec' = 'zstd',
  'write.target-file-size-bytes' = '536870912',
  'write.distribution-mode' = 'hash'
);

ALTER TABLE lh_silver.dwd_gantry_capture WRITE ORDERED BY (gantry_id ASC, event_time ASC);

-- 收费站抓拍
CREATE TABLE IF NOT EXISTS lh_silver.dwd_station_capture (
  event_id string, event_type string, source_system string, source_event_type string,
  source_key string, source_version string, operation string,
  event_time timestamp, business_date date, ingest_time timestamp,
  plate_key string, plate_masked string, plate_color_code smallint, vehicle_type_code string,
  facility_id string, facility_code string, station_id string, lane_id string,
  road_code string, section_code string, org_code string,
  travel_direction string, passage_direction string,
  longitude decimal(10,6), latitude decimal(10,6), coordinate_system string,
  media_id string, confidence smallint, quality_flags array<string>,
  dimension_version timestamp, schema_version int, raw_ref string,
  is_current boolean, is_deleted boolean, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912','write.distribution-mode'='hash');

-- 省界抓拍
CREATE TABLE IF NOT EXISTS lh_silver.dwd_boundary_capture (
  event_id string, event_type string, source_system string, source_event_type string,
  source_key string, source_version string, operation string,
  event_time timestamp, business_date date, ingest_time timestamp,
  plate_key string, plate_masked string, plate_color_code smallint, vehicle_type_code string,
  facility_id string, facility_code string, boundary_id string, gantry_id string,
  adjacent_province string, road_code string, section_code string, org_code string,
  travel_direction string, longitude decimal(10,6), latitude decimal(10,6), coordinate_system string,
  media_id string, confidence smallint, quality_flags array<string>,
  dimension_version timestamp, schema_version int, raw_ref string,
  is_current boolean, is_deleted boolean, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912','write.distribution-mode'='hash');

-- 服务区抓拍
CREATE TABLE IF NOT EXISTS lh_silver.dwd_service_area_capture (
  event_id string, event_type string, source_system string, source_event_type string,
  source_key string, source_version string, operation string,
  event_time timestamp, business_date date, ingest_time timestamp,
  plate_key string, plate_masked string, plate_color_code smallint, vehicle_type_code string,
  facility_id string, facility_code string, service_area_id string,
  entrance_type string, lane_code string, travel_direction string, passage_direction string,
  stay_seconds int, road_code string, section_code string, org_code string,
  longitude decimal(10,6), latitude decimal(10,6), coordinate_system string,
  media_id string, confidence smallint, quality_flags array<string>,
  dimension_version timestamp, schema_version int, raw_ref string,
  is_current boolean, is_deleted boolean, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912','write.distribution-mode'='hash');

-- 称重
CREATE TABLE IF NOT EXISTS lh_silver.dwd_weigh_event (
  event_id string, event_type string, source_system string, source_event_type string,
  source_key string, source_version string, operation string,
  event_time timestamp, business_date date, ingest_time timestamp,
  plate_key string, plate_masked string, plate_color_code smallint, vehicle_type_code string,
  facility_id string, facility_code string, weigh_point_id string,
  axle_count smallint, weight_kg int, overload_kg int, speed_kph decimal(6,2),
  road_code string, section_code string, org_code string,
  longitude decimal(10,6), latitude decimal(10,6), coordinate_system string,
  media_id string, quality_flags array<string>,
  dimension_version timestamp, schema_version int, raw_ref string,
  is_current boolean, is_deleted boolean, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912','write.distribution-mode'='hash');

-- 收费交易
CREATE TABLE IF NOT EXISTS lh_silver.dwd_toll_transaction (
  event_id string, event_type string, source_system string, source_event_type string,
  source_key string, source_version string, operation string,
  event_time timestamp, business_date date, ingest_time timestamp,
  plate_key string, plate_masked string, plate_color_code smallint,
  vehicle_type_code string, vehicle_class smallint,
  entry_station_id string, exit_station_id string, entry_lane_id string, exit_lane_id string,
  entry_time timestamp, exit_time timestamp,
  fee_amount_fen bigint, transaction_type string, payment_type string,
  axle_count smallint, weight_kg int,
  road_code string, section_code string, org_code string,
  quality_flags array<string>, dimension_version timestamp, schema_version int, raw_ref string,
  is_current boolean, is_deleted boolean, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912','write.distribution-mode'='hash');

-- 出入口
CREATE TABLE IF NOT EXISTS lh_silver.dwd_toll_entry (
  event_id string, event_type string, source_system string, source_event_type string,
  source_key string, source_version string, operation string,
  event_time timestamp, business_date date, ingest_time timestamp,
  plate_key string, plate_masked string, vehicle_class smallint, vehicle_type_code string,
  station_id string, lane_id string, road_code string, section_code string, org_code string,
  quality_flags array<string>, dimension_version timestamp, schema_version int, raw_ref string,
  is_current boolean, is_deleted boolean, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912','write.distribution-mode'='hash');

CREATE TABLE IF NOT EXISTS lh_silver.dwd_toll_exit (
  event_id string, event_type string, source_system string, source_event_type string,
  source_key string, source_version string, operation string,
  event_time timestamp, business_date date, ingest_time timestamp,
  plate_key string, plate_masked string, vehicle_class smallint, vehicle_type_code string,
  station_id string, lane_id string, fee_amount_fen bigint,
  road_code string, section_code string, org_code string,
  quality_flags array<string>, dimension_version timestamp, schema_version int, raw_ref string,
  is_current boolean, is_deleted boolean, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912','write.distribution-mode'='hash');

-- 轨迹
CREATE TABLE IF NOT EXISTS lh_silver.dwd_vehicle_trajectory (
  cid                  string,
  plate_key            string,
  plate_masked         string,
  enter_time           timestamp,
  exit_time            timestamp,
  enter_station_id     string,
  exit_station_id      string,
  point_count          int,
  completion_status    string,
  route_scope          string,
  trajectory_version   int,
  algorithm_version    string,
  org_code             string,
  quality_flags        array<string>,
  business_date        date,
  is_deleted           boolean,
  updated_at           timestamp
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912','write.distribution-mode'='hash');

CREATE TABLE IF NOT EXISTS lh_silver.dwd_trajectory_point (
  cid             string,
  point_uuid      string,
  point_time      timestamp,
  lon             decimal(10,6),
  lat             decimal(10,6),
  facility_id     string,
  point_type      string,
  speed_kph       decimal(6,2),
  source_event_id string,
  business_date   date,
  quality_flags   array<string>
)
USING iceberg
PARTITIONED BY (days(business_date), bucket(64, cid))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912');

-- 位置
CREATE TABLE IF NOT EXISTS lh_silver.dwd_vehicle_location (
  event_id string, event_type string, source_system string, source_event_type string,
  event_time timestamp, business_date date, ingest_time timestamp,
  plate_key string, plate_masked string, device_id string,
  lon decimal(10,6), lat decimal(10,6), coordinate_system string,
  speed_kph decimal(6,2), accuracy_m decimal(6,2), direction_deg decimal(6,2),
  quality_flags array<string>, raw_ref string  -- v1.2 修复 C-045：删除重复声明的 business_date
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='536870912');

-- 迟到隔离
CREATE TABLE IF NOT EXISTS lh_silver.dwd_late_event (
  event_id string, event_type string, event_time timestamp, ingest_time timestamp,
  plate_key string, lateness_seconds bigint, payload string, created_at timestamp
)
USING iceberg PARTITIONED BY (days(cast(event_time as date)))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

-- -----------------------------------------------------------------------------
-- 3. Gold
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lh_gold.dws_gantry_traffic_5m (
  window_start timestamp, window_end timestamp, business_date date,
  gantry_id string, gantry_code string, road_code string, section_code string,
  org_code string, travel_direction string,
  capture_cnt bigint, vehicle_cnt bigint, heavy_cnt bigint, valid_cnt bigint,
  computed_at timestamp, algorithm_version string, is_streaming boolean
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd','write.target-file-size-bytes'='268435456');

CREATE TABLE IF NOT EXISTS lh_gold.dws_station_traffic_5m (
  window_start timestamp, window_end timestamp, business_date date,
  station_id string, station_code string, road_code string, section_code string,
  org_code string, passage_direction string,
  capture_cnt bigint, vehicle_cnt bigint, etc_cnt bigint, mtc_cnt bigint,
  computed_at timestamp, algorithm_version string, is_streaming boolean
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_gold.dws_section_traffic_1h (
  window_start timestamp, window_end timestamp, business_date date,
  section_id string, road_code string, org_code string, travel_direction string,
  flow_cnt bigint, avg_speed_kph decimal(6,2), congestion_index decimal(6,3),
  computed_at timestamp, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_gold.dws_boundary_traffic_1d (
  business_date date, boundary_id string, boundary_code string,
  adjacent_province string, org_code string,
  in_cnt bigint, out_cnt bigint, vehicle_cnt bigint,
  computed_at timestamp, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_gold.dws_service_area_traffic_1h (
  window_start timestamp, window_end timestamp, business_date date,
  service_area_id string, road_code string, org_code string, travel_direction string,
  enter_cnt bigint, exit_cnt bigint, presence_cnt bigint, avg_stay_seconds int,
  computed_at timestamp, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_gold.dws_toll_fee_1d (
  business_date date, station_id string, org_code string, road_code string,
  fee_fen bigint, reversal_fen bigint, transaction_cnt bigint, vehicle_cnt bigint,
  etc_fee_fen bigint, mtc_fee_fen bigint,
  computed_at timestamp, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_gold.dws_equipment_availability_1d (
  business_date date, device_type string, org_code string, facility_id string,
  online_minutes int, expected_minutes int, availability decimal(6,4),
  fault_cnt int, computed_at timestamp, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_gold.dws_incident_1d (
  business_date date, section_id string, org_code string, incident_type string,
  incident_cnt int, rescue_cnt int, avg_dispose_minutes int, avg_rescue_minutes int,
  computed_at timestamp, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_gold.dws_trajectory_1d (
  business_date date, org_code string, vehicle_type string,
  trip_cnt bigint, complete_cnt bigint, incomplete_cnt bigint,
  cross_province_cnt bigint, avg_points decimal(10,2), avg_duration_minutes int,
  computed_at timestamp, algorithm_version string
)
USING iceberg PARTITIONED BY (days(business_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

-- -----------------------------------------------------------------------------
-- 4. 维度 SCD2（示例 3 张，其余同构）
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lh_dim.dim_gantry (
  dimension_id string, gantry_id string, gantry_code string, gantry_name string,
  road_code string, section_code string, org_code string,
  longitude decimal(10,6), latitude decimal(10,6), pile_no string, status string,
  source_system string, source_version string,
  valid_from timestamp, valid_to timestamp, is_current boolean, updated_at timestamp
)
USING iceberg PARTITIONED BY (bucket(16, gantry_id))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_dim.dim_toll_station (
  dimension_id string, station_id string, station_code string, station_name string,
  road_code string, section_code string, org_code string,
  longitude decimal(10,6), latitude decimal(10,6), status string,
  source_system string, source_version string,
  valid_from timestamp, valid_to timestamp, is_current boolean, updated_at timestamp
)
USING iceberg PARTITIONED BY (bucket(16, station_id))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_dim.dim_organization (
  dimension_id string, org_code string, org_name string, parent_code string,
  level int, path string, status string,
  source_system string, source_version string,
  valid_from timestamp, valid_to timestamp, is_current boolean, updated_at timestamp
)
USING iceberg PARTITIONED BY (bucket(16, org_code))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

-- 其余：dim_road / dim_section / dim_toll_lane / dim_service_area / dim_boundary /
--       dim_weigh_point / dim_camera / dim_device / dim_vehicle_type 同构。

-- -----------------------------------------------------------------------------
-- 5. 元数据
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lh_meta.metric_registry (
  metric_id string, name_cn string, definition string, grain string,
  numerator string, denominator string, filter_expr string, distinct_key string,
  timezone string, allowed_late_seconds bigint, recompute_rule string,
  precision_type string, owner string, freshness_sla_seconds bigint,
  version string, deprecated_at date, updated_at timestamp
)
USING iceberg PARTITIONED BY (bucket(8, metric_id))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_meta.ingest_watermark (
  dataset string, part_key string, last_event_time timestamp, last_offset bigint,
  row_count bigint, updated_at timestamp
)
USING iceberg PARTITIONED BY (bucket(16, dataset))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

CREATE TABLE IF NOT EXISTS lh_meta.dq_result (
  biz_date date, rule_id string, dataset string, total_cnt bigint, failed_cnt bigint,
  fail_rate decimal(10,6), status string, detail string, checked_at timestamp
)
USING iceberg PARTITIONED BY (days(biz_date))
TBLPROPERTIES ('format-version'='2','write.parquet.compression-codec'='zstd');

-- -----------------------------------------------------------------------------
-- 6. 维护命令（由调度器调用，非一次性执行）
-- -----------------------------------------------------------------------------
-- CALL lh_catalog.system.rewrite_data_files(table => 'lh_silver.dwd_gantry_capture', options => map('target-file-size-bytes','536870912','min-input-files','5'));
-- CALL lh_catalog.system.rewrite_manifests(table => 'lh_silver.dwd_gantry_capture');
-- CALL lh_catalog.system.expire_snapshots(table => 'lh_silver.dwd_gantry_capture', older_than => TIMESTAMP '2026-12-04 00:00:00', retain_last => 10);
-- CALL lh_catalog.system.remove_orphan_files(table => 'lh_silver.dwd_gantry_capture', older_than => TIMESTAMP '2026-12-01 00:00:00', dry_run => true);

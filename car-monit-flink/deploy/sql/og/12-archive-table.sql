-- ============================================================================
-- openGauss 原始事件归档表（对应 PG 版 deploy/sql/02-trail-tables.sql 的 ods_raw_event_archive）
--
-- 为什么单独拆出来：02-trail-tables.sql 里混了 PG 声明式分区（PARTITION BY RANGE +
-- PARTITION OF）与 ensure_trail_partition() 函数，openGauss 整份都跑不了；而归档表本身
-- 是普通行存表（jsonb + 主键），openGauss 完全支持，只需单独执行这一段。
-- ============================================================================
SET search_path TO jl_data01;

CREATE TABLE IF NOT EXISTS ods_raw_event_archive (
  event_id varchar(128) PRIMARY KEY,
  state_type varchar(64),
  source_table varchar(128),
  plate_key varchar(64),
  plate_raw varchar(64),
  capture_time timestamp(6),
  ingest_time timestamp(6),
  location_code varchar(128),
  payload jsonb,
  kafka_topic varchar(128),
  kafka_partition int4,
  kafka_offset int8,
  created_at timestamp(6) DEFAULT now()
);
COMMENT ON TABLE ods_raw_event_archive IS 'Kafka 原始事件全量归档，用于超保留期回放与审计';

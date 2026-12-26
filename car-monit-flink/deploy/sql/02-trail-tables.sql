-- ============================================================================
-- 轨迹拟合表、原始事件归档表、ES 同步 Outbox
-- @description
--   1) zdata_trail_fitting 按 extime 日分区。分区表无法建立「不含分区键」的全局唯一约束，
--      因此写入幂等不依赖 ON CONFLICT，而是 Sink 内「按 cid + 日区间 DELETE 后 INSERT」，
--      同一事务内完成，等价于 upsert。
--   2) ods_raw_event_archive 保存 Kafka 原始事件全量 JSON，解决 Kafka 保留期不足时的回放问题。
--   3) search_sync_outbox 与轨迹行同事务写入，供 relay 同步 ES，保证 DB→ES 可对账。
-- @author deepseek-v4.1-flash
-- @date 2026-12-02
-- ============================================================================

SET search_path TO jl_data01;

-- ---------------------------------------------------------------------------
-- 车辆出入口拟合轨迹表（日分区，按 extime）
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS zdata_trail_fitting (
  "cid" text,
  "enaxlecount" int2,
  "entime" timestamp(6),
  "entolllaneid" text,
  "entollstationid" text,
  "entollstationname" text,
  "envehicleclass" int2,
  "envehicleid" text,
  "envehicletype" int2,
  "enweight" int4,
  "extime" timestamp(6),
  "extolllaneid" text,
  "extollstationid" text,
  "extollstationname" text,
  "exvehicleclass" int2,
  "exvehicleid" text,
  "exvehicletype" int2,
  "exweight" int4,
  "trailpoints" text[] NOT NULL,
  "trailtype" int4
) PARTITION BY RANGE ("extime");

-- 默认分区兜底：未预建日分区的数据不会写入失败，避免因分区维护延迟造成链路中断
CREATE TABLE IF NOT EXISTS zdata_trail_fitting_default
  PARTITION OF zdata_trail_fitting DEFAULT;

COMMENT ON TABLE zdata_trail_fitting IS '车辆出入口拟合轨迹表（按月分区，按 extime 分区）';
COMMENT ON COLUMN zdata_trail_fitting.cid IS '轨迹唯一标识（cid）';
COMMENT ON COLUMN zdata_trail_fitting.trailpoints IS '拟合轨迹点集合，每个元素一条 JSON 字符串';
COMMENT ON COLUMN zdata_trail_fitting.trailtype IS '轨迹类型：0=不完整，1=完整';

-- ---------------------------------------------------------------------------
-- 月分区维护函数：调度任务按日调用 ensure_trail_partition(date)，实际映射到所在月分区
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION ensure_trail_partition_month(p_month date) RETURNS void AS $$
DECLARE
  v_start date := date_trunc('month', p_month)::date;
  v_end   date := (date_trunc('month', p_month) + interval '1 month')::date;
  part_name text := 'zdata_trail_fitting_p' || to_char(v_start, 'YYYYMM');
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_class WHERE relname = part_name) THEN
    EXECUTE format(
      'CREATE TABLE %I PARTITION OF zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)',
      part_name, v_start::timestamp, v_end::timestamp);
  END IF;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION ensure_trail_partition(p_day date) RETURNS void AS $$
BEGIN
  PERFORM ensure_trail_partition_month(p_day);
END;
$$ LANGUAGE plpgsql;

-- 预建当月与前后各 1 个月分区（可重复执行）
DO $$
DECLARE m date;
BEGIN
  FOR m IN SELECT generate_series(date_trunc('month', current_date - interval '1 month')::date,
                                  date_trunc('month', current_date + interval '1 month')::date,
                                  interval '1 month')::date
  LOOP
    PERFORM ensure_trail_partition_month(m);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- 原始事件归档：全量 JSON，按事件 ID 幂等
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- GaussDB → ES 同步 Outbox（与现网表结构一致）
-- ---------------------------------------------------------------------------
CREATE SEQUENCE IF NOT EXISTS search_sync_outbox_id_seq START 1;

CREATE TABLE IF NOT EXISTS search_sync_outbox (
  "id" int8 NOT NULL DEFAULT nextval('search_sync_outbox_id_seq'::regclass),
  "event_id" varchar(64) NOT NULL,
  "table_name" varchar(64) NOT NULL,
  "pk" varchar(100) NOT NULL,
  "op" varchar(8) NOT NULL,
  "event_time" timestamp(6) NOT NULL,
  "payload" text,
  "schema_version" int4 NOT NULL DEFAULT 1,
  "status" varchar(16) NOT NULL DEFAULT 'PENDING',
  "retry_count" int4 NOT NULL DEFAULT 0,
  "last_error" varchar(500),
  "created_at" timestamp(6) NOT NULL DEFAULT now(),
  "sent_at" timestamp(6)
);
COMMENT ON TABLE search_sync_outbox IS 'GaussDB->ES 同步 Outbox；与事实行同事务写入，relay 消费后置 SENT';

-- 轨迹点地名/位置字典（轨迹点解析 locationCode -> 站名/桩号/经纬度）。
-- 2026-12-07 全链路测试发现：e2e 环境缺该表导致 /base/sysutil/carTrackQueryByCarNo
-- 轨迹点回查 500（relation zdata_location_dict does not exist）。
CREATE TABLE IF NOT EXISTS jl_data01.zdata_location_dict (
    id INTEGER,
    type TEXT,
    name TEXT,
    raw_code TEXT,
    standard_code TEXT,
    roadcode TEXT,
    roadname TEXT,
    sectioncode TEXT,
    sectionname TEXT,
    tollcode TEXT,
    tollname TEXT,
    orgcode TEXT,
    orgname TEXT,
    created_at timestamp,
    updated_at timestamp,
    latitude DOUBLE PRECISION,
    longitude DOUBLE PRECISION,
    pile_no_k TEXT,
    pile_no TEXT,
    direction TEXT,
    remark TEXT
);
COMMENT ON TABLE jl_data01.zdata_location_dict IS '位置字典：locationCode -> 站名/桩号/经纬度（轨迹点解析用）';

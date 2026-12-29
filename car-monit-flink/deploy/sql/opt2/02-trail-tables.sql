-- ============================================================================
-- opt2（第十四轮）轨迹聚合表、ES Outbox、原始归档：最终 DDL
-- 依据：docs/flink/33-流水表与轨迹表全链路优化v2-25M实测.md
-- 说明：
--   1) zdata_trail_fitting 按 extime 月分区（2026-12-26 改造：原日分区 94 个，
--      月分区后 90 天窗口只需 4 个分区，规划/裁剪/索引维护开销显著下降）；
--      ensure_trail_partition_month(p_month) 建月分区，ensure_trail_partition(p_day)
--      保留同名入参并路由到该日所在月份，兼容历史调度任务。
--      trailpoints_bin 为 codec v2（delta + varint，约 26 B/点，版本号 0x02），
--      布局见 car-monit-lakehouse/scripts/pg18-flow-opt.py encode_trailpoints_v2。
--   2) search_sync_outbox：PK(id) + 仅 PENDING 的部分索引；payload 为 v4 紧凑
--      ES 文档 JSON（字段见 docs/flink/33 §2.5、§4.2）。
--   3) ods_raw_event_archive：payload_z 为 zlib 压缩的原始 JSON UTF-8 字节，
--      payload_codec=1 表示 zlib；删冗余 plate_key，改按 plate_raw 建索引。
-- ============================================================================
SET search_path TO jl_data01;

-- 车辆出入口拟合轨迹表（18 列，按 extime 月分区）
CREATE TABLE IF NOT EXISTS "zdata_trail_fitting" (
  "big_id" bigint NOT NULL,
  "extime" timestamp(6),
  "entime" timestamp(6),
  "en_station_id" smallint,
  "ex_station_id" smallint,
  "en_lane_id" smallint,
  "ex_lane_id" smallint,
  "en_axle_count" smallint,
  "en_vehicle_class" smallint,
  "ex_vehicle_class" smallint,
  "en_vehicle_type" smallint,
  "ex_vehicle_type" smallint,
  "en_weight" integer,
  "ex_weight" integer,
  "trail_type" smallint,
  "point_count" smallint,
  "plate" varchar(16),
  "trailpoints_bin" bytea,
  "cid" uuid,
  "version_no" smallint NOT NULL DEFAULT 1,
  "updated_at" timestamp(6)
) PARTITION BY RANGE ("extime");
COMMENT ON TABLE "zdata_trail_fitting" IS '车辆出入口拟合轨迹表（按月分区，按 extime；opt2 紧凑字段 + 轨迹点 codec v2）';

-- 月分区维护函数：入参为月内任意日期，统一建 [当月1日, 次月1日) 的月分区。
CREATE OR REPLACE FUNCTION ensure_trail_partition_month(p_month date) RETURNS void AS $$
DECLARE
  v_start date := date_trunc('month', p_month)::date;
  v_end   date := (date_trunc('month', p_month) + interval '1 month')::date;
  part_name text := 'zdata_trail_fitting_p' || to_char(v_start, 'YYYYMM');
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                 WHERE n.nspname = 'jl_data01' AND c.relname = part_name) THEN
    EXECUTE format(
      'CREATE TABLE IF NOT EXISTS jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)',
      part_name, v_start::timestamp, v_end::timestamp);
  END IF;
END;
$$ LANGUAGE plpgsql;

-- 兼容旧调用方：调度任务按日调用 ensure_trail_partition(date)，实际映射到所在月分区。
CREATE OR REPLACE FUNCTION ensure_trail_partition(p_day date) RETURNS void AS $$
BEGIN
  PERFORM jl_data01.ensure_trail_partition_month(p_day);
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
    PERFORM jl_data01.ensure_trail_partition_month(m);
  END LOOP;
END $$;
COMMENT ON COLUMN "zdata_trail_fitting".trailpoints_bin IS '轨迹点二进制编码 v2：byte0=0x02, byte1=N, 每点 delta-varint 时间/坐标 + 16B uuid + varint loc + 1B speed + 1B flags';
COMMENT ON COLUMN "zdata_trail_fitting".cid IS '轨迹唯一标识 uuid（md5(plateKey|最早点sourceKey)；06-cid-uuid.sql 由 bytea 迁移而来）';
COMMENT ON COLUMN "zdata_trail_fitting".version_no IS '轨迹版本号：首次发布=1，补点/回填每次 +1；重放不递增';
COMMENT ON COLUMN "zdata_trail_fitting".updated_at IS '当前版本写入时间';

-- ES 同步 Outbox（13 列）
CREATE TABLE IF NOT EXISTS "search_sync_outbox" (
  "id" bigint,
  "event_time" timestamp(6),
  "created_at" timestamp(6),
  "sent_at" timestamp(6),
  "table_name" smallint,
  "op" smallint,
  "schema_version" smallint,
  "status" smallint,
  "retry_count" smallint,
  "event_id" uuid,
  "pk" varchar(40),
  "last_error" varchar(200),
  "payload" text
);
COMMENT ON TABLE "search_sync_outbox" IS 'GaussDB->ES 同步 Outbox；opt2：PK(id) + 仅 PENDING 部分索引 + v4 紧凑 ES 文档 payload';
COMMENT ON COLUMN "search_sync_outbox".payload IS 'v4 紧凑 ES 文档 JSON（字段映射见 docs/flink/33 §2.5、§4.2；relay 原样发 Kafka）';

-- 原始事件归档（13 列）
CREATE TABLE IF NOT EXISTS "ods_raw_event_archive" (
  "capture_time" timestamp(6),
  "ingest_time" timestamp(6),
  "created_at" timestamp(6),
  "kafka_offset" bigint,
  "location_code" integer,
  "state_type" smallint,
  "source_table" smallint,
  "payload_codec" smallint,
  "kafka_topic" smallint,
  "kafka_partition" smallint,
  "plate_raw" varchar(16),
  "payload_z" bytea,
  "event_id" uuid
);
COMMENT ON TABLE "ods_raw_event_archive" IS 'Kafka 原始事件全量归档；opt2：payload zlib 压缩 + 删冗余 plate_key';
COMMENT ON COLUMN "ods_raw_event_archive".payload_z IS 'zlib 压缩后的原始事件 JSON（UTF-8）';
COMMENT ON COLUMN "ods_raw_event_archive".payload_codec IS 'payload 编码：0=原始 UTF-8，1=zlib';

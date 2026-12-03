-- ============================================================================
-- ES 检索索引同步配套表（Outbox 版本化、死信、对账结果）
--
-- 与 pro-business-api/src/main/resources/sql/v3/004_sync_tables.sql 保持同一契约：
-- 两条链路（Flink 写入侧 / API 消费侧）读写同一批表，字段名与语义必须一致。
--
-- 本脚本可重复执行；已存在的部署通过 DO 块做增量迁移。
-- @author claude-sonnet-4.5
-- @date 2026-12-03
-- ============================================================================

SET search_path TO jl_data01;

-- ---------------------------------------------------------------------------
-- 1) Outbox 版本列
--    ES 用 external_gte 版本控制解决「两个 relay 实例并发、旧快照覆盖新快照」的问题。
--    只靠 id 不行：同一业务行会被多次更新（轨迹补点、流水修正），id 不变但内容变了。
-- ---------------------------------------------------------------------------
CREATE SEQUENCE IF NOT EXISTS search_sync_outbox_version_seq START 1;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'jl_data01' AND table_name = 'search_sync_outbox' AND column_name = 'version'
  ) THEN
    ALTER TABLE jl_data01.search_sync_outbox
      ADD COLUMN "version" int8 NOT NULL DEFAULT nextval('jl_data01.search_sync_outbox_version_seq'::regclass);
    COMMENT ON COLUMN jl_data01.search_sync_outbox."version" IS '单调递增版本号，用于 ES external_gte 幂等覆盖';
  END IF;
END $$;

-- relay 只扫 PENDING：全表 status 索引在 8 亿级 outbox 上会退化，用部分索引
CREATE INDEX IF NOT EXISTS idx_outbox_pending
  ON search_sync_outbox (id) WHERE status = 'PENDING';

-- 按业务表排查同步滞后
CREATE INDEX IF NOT EXISTS idx_outbox_table_status
  ON search_sync_outbox (table_name, status, id);

-- ---------------------------------------------------------------------------
-- 2) 死信：重试耗尽后落库，支持按时间桶重放
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS search_sync_dlq (
  "id" bigserial PRIMARY KEY,
  "event_id" varchar(64),
  "table_name" varchar(64) NOT NULL,
  "pk" varchar(100) NOT NULL,
  "op" varchar(8),
  "event_time" timestamp(6),
  "payload" text,
  "error_message" varchar(1000),
  "retry_count" int NOT NULL DEFAULT 0,
  "resolved" boolean NOT NULL DEFAULT false,
  "created_at" timestamp(6) NOT NULL DEFAULT now(),
  "resolved_at" timestamp(6)
);

CREATE INDEX IF NOT EXISTS idx_search_sync_dlq_unresolved
  ON search_sync_dlq (resolved, created_at DESC);

COMMENT ON TABLE search_sync_dlq IS 'ES 同步死信：重试耗尽后落库，支持按时间桶重放';

-- ---------------------------------------------------------------------------
-- 3) 对账结果：按时间桶比对 GaussDB 行数与 ES 文档数
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS search_sync_reconcile (
  "id" bigserial PRIMARY KEY,
  "table_name" varchar(64) NOT NULL,
  "bucket_start" timestamp(6) NOT NULL,
  "bucket_end" timestamp(6) NOT NULL,
  "gauss_count" int8 NOT NULL,
  "es_count" int8 NOT NULL,
  "diff" int8 NOT NULL,
  "drift_ratio" numeric(10,6) NOT NULL DEFAULT 0,
  "status" varchar(16) NOT NULL DEFAULT 'OK',
  "repaired" int4 NOT NULL DEFAULT 0,
  "checked_at" timestamp(6) NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_search_sync_reconcile_lookup
  ON search_sync_reconcile (table_name, bucket_start DESC);

COMMENT ON TABLE search_sync_reconcile IS 'GaussDB↔ES 对账结果（按时间桶），差异超阈值需告警并补写';

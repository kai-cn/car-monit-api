-- ===========================================================================
-- Outbox v2 表结构（与 04-cdc-v2.sql 分离）
--
-- 为什么单独一个文件：
--   1) 本地/CI 的 E2E 用内嵌 PG 跑「模拟器 → Kafka → Flink → 轨迹表 + Outbox」，
--      需要这张表，但不需要 publication / 复制槽 / ALTER SYSTEM 这些超户操作；
--   2) 生产按 01 → 02 → 03 → 05 → 04 顺序执行即可，本文件全部 IF NOT EXISTS，可重复执行。
-- ===========================================================================
-- 必须在文件开头切 schema：init-db.sh 是「一个文件一个 psql 会话」，
-- search_path 不跨会话继承；漏了这句会把对象全建到 public，
-- 而 sink/relay 用的是 jl_data01.xxx 限定名 → 轨迹事务整体回滚（表 0 行）。
SET search_path TO jl_data01;

-- ---------------------------------------------------------------------------
-- 0) 序列 —— 必须全部建在 CREATE TABLE 之前
--    原因：version 列的 DEFAULT 是 nextval('..._version_seq')，建表时 PG 会立刻
--    解析该序列；若序列尚未创建，CREATE TABLE 直接报
--    「relation "search_sync_outbox_v2_version_seq" does not exist」。
-- ---------------------------------------------------------------------------

-- 主键序列：只负责给 id 发号，不参与版本。
CREATE SEQUENCE IF NOT EXISTS search_sync_outbox_v2_id_seq START 1;

-- 版本序列：**与 outbox 表解耦**，在**写入时**分配（见下面 version 列的 DEFAULT），relay 只读不改。
-- 为什么不复用 outbox.id：表被 TRUNCATE/DROP 重建后 id 从 1 重来，而 ES 的 external_gte
-- 要求版本单调，一旦回退就全部 409（静默停更）。
-- 为什么不在 relay 发送时取号：relay 用 FOR UPDATE SKIP LOCKED 把一批行切给多个实例，
-- 取号点与切分点不同序 → 同一 pk 的 id=6 可能拿到比 id=5 更小的版本，旧内容覆盖新内容。
-- 为什么放在写入侧（DEFAULT）而不是应用显式传：插入语句不需要知道版本号的存在，
-- 任何写入路径（sink / 模拟器 / 手工修数）都自动拿到单调版本，不会漏。
-- 起点 1e14 高于历史「epoch*10^12+id」可能达到的 2e12，升级不会倒退。
--
-- ⚠ 上线后**禁止 DROP 这个序列**（`DROP TABLE ... CASCADE` 也会连带删掉它）：
--    重建后从 1e14+1 重新发号，而 ES 里已有更大的 _version，external_gte 会把新文档全部拒掉（409），
--    表现为「库里有数据、ES 静默停更」。只能 `TRUNCATE` 表（序列不受影响），不能删序列。
--    确需重建时，把 START WITH 改成「当前最大版本 + 1」，或先清空对应索引。
CREATE SEQUENCE IF NOT EXISTS search_sync_outbox_v2_version_seq START WITH 100000000000001;

-- 跨月删除事件的去重键需要单调分量：同一 cid 的 extime 来回改（X→Y→X→Y）时，
-- 第二次「旧月 D」与第一次内容完全相同，event_id 撞车会被 ON CONFLICT DO NOTHING 吞掉，
-- 结果旧月文档永久残留。删除本身幂等，多一条 D 无害，因此用序列保证键唯一。
CREATE SEQUENCE IF NOT EXISTS search_sync_outbox_v2_delete_seq START 1;

-- ---------------------------------------------------------------------------
-- 1) Outbox v2
--    与事实行同事务写入；relay 用 FOR UPDATE SKIP LOCKED 批量取 PENDING。
--    event_id 唯一 → 作业重放不会产生重复事件（ON CONFLICT DO NOTHING）。
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS search_sync_outbox_v2 (
  "id" int8 NOT NULL DEFAULT nextval('search_sync_outbox_v2_id_seq'::regclass),
  "event_id" varchar(96) NOT NULL,
  "table_name" varchar(64) NOT NULL,
  "pk" varchar(100) NOT NULL,
  "op" varchar(8) NOT NULL,
  "event_time" timestamp(6) NOT NULL,
  "payload" text,
  "version" int8 NOT NULL DEFAULT nextval('search_sync_outbox_v2_version_seq'::regclass),
  "schema_version" int4 NOT NULL DEFAULT 2,
  "status" varchar(16) NOT NULL DEFAULT 'PENDING',
  "retry_count" int4 NOT NULL DEFAULT 0,
  "last_error" varchar(500),
  "created_at" timestamp(6) NOT NULL DEFAULT now(),
  "sent_at" timestamp(6),
  CONSTRAINT search_sync_outbox_v2_pkey PRIMARY KEY ("id")
);
COMMENT ON TABLE search_sync_outbox_v2 IS 'v2 Outbox：轨迹行与事件同事务写入，relay 发 Kafka 后置 SENT';
COMMENT ON COLUMN search_sync_outbox_v2."version" IS 'ES external_gte 版本号；写入时由 version_seq 分配，relay 原样透传';

CREATE UNIQUE INDEX IF NOT EXISTS uq_outbox_v2_event_id ON search_sync_outbox_v2 ("event_id");
CREATE INDEX IF NOT EXISTS idx_outbox_v2_pending ON search_sync_outbox_v2 ("status", "id");

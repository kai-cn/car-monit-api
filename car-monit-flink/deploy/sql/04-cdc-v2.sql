-- ============================================================================
-- v2 变更捕获前置条件（DBA 执行；顺序：探测 → 预检 → DDL）
--
-- @description
--   1) 为 8 张 ODS 表设置 REPLICA IDENTITY（USING INDEX，称重表因 datauuid 可空用 FULL）；
--   2) 业务时间列加不可变触发器（USING INDEX 下 UPDATE 没有 old tuple，只能从源头禁止改时间）；
--   3) 建 publication（pgoutput）与最小权限复制账号；
--   4) 模拟器审计表 + 复制槽 WAL 上限。
--
--   注意：v2 Outbox 表在 05-outbox-v2.sql；本文件**不依赖**它，两者顺序可互换，
--        但建议按 01→02→03→05→04 执行（先表结构，再 CDC 前置）。
--
--   执行前提：wal_level=logical、max_replication_slots>=10（§17.B 能力探测先跑）。
--   GaussDB 老内核若没有 max_slot_wal_keep_size，跳过文件末尾的 ALTER SYSTEM 即可。
--
--   幂等：可重复执行；REPLICA IDENTITY/触发器/pub 均有存在性判断。
-- @author deepseek-v4.1-flash
-- @date 2026-12-05
-- ============================================================================

SET search_path TO jl_data01;

-- ---------------------------------------------------------------------------
-- 0) 唯一索引兜底
--    03-indexes.sql 已建；生产若在 8 亿级表上补建，请改用 CREATE INDEX CONCURRENTLY
--    并在低峰执行（CONCURRENTLY 不能出现在事务块里，故不写进本文件）。
-- ---------------------------------------------------------------------------
CREATE UNIQUE INDEX IF NOT EXISTS uq_gantry_big_id
  ON ods_rt_szdn_snapshot_flow_addcode (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_prov_big_id
  ON ods_rt_szdn_snapshot_flow_provcapture_addcode (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_station_big_id
  ON ods_rt_szdn_snapshot_flow_stationcapture_addcode (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_fee_records_big_id
  ON ods_lwzxsfsj_fee_records_01 (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_fee_station_enter_big_id
  ON ods_lwzxsfsj_fee_station_enter_01 (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_fee_station_exit_big_id
  ON ods_lwzxsfsj_fee_station_exit_01 (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_service_area_big_id
  ON ods_cxzt_fwqclls (big_id);

-- ---------------------------------------------------------------------------
-- 1) REPLICA IDENTITY
--    USING INDEX 要求索引：唯一、非部分、非表达式、键列 NOT NULL。
--    称重表 datauuid 可空 → 只能用 FULL（WAL 放大，但该表量级最小）。
-- ---------------------------------------------------------------------------
ALTER TABLE ods_rt_szdn_snapshot_flow_addcode REPLICA IDENTITY USING INDEX uq_gantry_big_id;
ALTER TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode REPLICA IDENTITY USING INDEX uq_prov_big_id;
ALTER TABLE ods_rt_szdn_snapshot_flow_stationcapture_addcode REPLICA IDENTITY USING INDEX uq_station_big_id;
ALTER TABLE ods_lwzxsfsj_fee_records_01 REPLICA IDENTITY USING INDEX uq_fee_records_big_id;
ALTER TABLE ods_lwzxsfsj_fee_station_enter_01 REPLICA IDENTITY USING INDEX uq_fee_station_enter_big_id;
ALTER TABLE ods_lwzxsfsj_fee_station_exit_01 REPLICA IDENTITY USING INDEX uq_fee_station_exit_big_id;
ALTER TABLE ods_cxzt_fwqclls REPLICA IDENTITY USING INDEX uq_service_area_big_id;
ALTER TABLE ods_szdn_province_border_vehicle_weight_newstructure REPLICA IDENTITY FULL;

-- ---------------------------------------------------------------------------
-- 2) 业务时间不可变
--    用 to_jsonb 取列值，避免为 8 张表各写一个函数；UPDATE 是低频路径，开销可接受。
--    DELETE 不触发（DELETE 没有 NEW）。
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION forbid_biz_time_change() RETURNS trigger AS $$
BEGIN
  IF to_jsonb(NEW) ->> TG_ARGV[0] IS DISTINCT FROM to_jsonb(OLD) ->> TG_ARGV[0] THEN
    RAISE EXCEPTION 'business time is immutable: %.%', TG_TABLE_NAME, TG_ARGV[0]
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_immutable_biz_time ON ods_rt_szdn_snapshot_flow_addcode;
CREATE TRIGGER trg_immutable_biz_time BEFORE UPDATE ON ods_rt_szdn_snapshot_flow_addcode
  FOR EACH ROW EXECUTE FUNCTION forbid_biz_time_change('snapshottime');

DROP TRIGGER IF EXISTS trg_immutable_biz_time ON ods_rt_szdn_snapshot_flow_provcapture_addcode;
CREATE TRIGGER trg_immutable_biz_time BEFORE UPDATE ON ods_rt_szdn_snapshot_flow_provcapture_addcode
  FOR EACH ROW EXECUTE FUNCTION forbid_biz_time_change('headcapturetime');

DROP TRIGGER IF EXISTS trg_immutable_biz_time ON ods_rt_szdn_snapshot_flow_stationcapture_addcode;
CREATE TRIGGER trg_immutable_biz_time BEFORE UPDATE ON ods_rt_szdn_snapshot_flow_stationcapture_addcode
  FOR EACH ROW EXECUTE FUNCTION forbid_biz_time_change('snapshottime');

DROP TRIGGER IF EXISTS trg_immutable_biz_time ON ods_cxzt_fwqclls;
CREATE TRIGGER trg_immutable_biz_time BEFORE UPDATE ON ods_cxzt_fwqclls
  FOR EACH ROW EXECUTE FUNCTION forbid_biz_time_change('crosstime');

DROP TRIGGER IF EXISTS trg_immutable_biz_time ON ods_szdn_province_border_vehicle_weight_newstructure;
CREATE TRIGGER trg_immutable_biz_time BEFORE UPDATE ON ods_szdn_province_border_vehicle_weight_newstructure
  FOR EACH ROW EXECUTE FUNCTION forbid_biz_time_change('checkTime');

DROP TRIGGER IF EXISTS trg_immutable_biz_time ON ods_lwzxsfsj_fee_records_01;
CREATE TRIGGER trg_immutable_biz_time BEFORE UPDATE ON ods_lwzxsfsj_fee_records_01
  FOR EACH ROW EXECUTE FUNCTION forbid_biz_time_change('transtime');

DROP TRIGGER IF EXISTS trg_immutable_biz_time ON ods_lwzxsfsj_fee_station_enter_01;
CREATE TRIGGER trg_immutable_biz_time BEFORE UPDATE ON ods_lwzxsfsj_fee_station_enter_01
  FOR EACH ROW EXECUTE FUNCTION forbid_biz_time_change('entime');

DROP TRIGGER IF EXISTS trg_immutable_biz_time ON ods_lwzxsfsj_fee_station_exit_01;
CREATE TRIGGER trg_immutable_biz_time BEFORE UPDATE ON ods_lwzxsfsj_fee_station_exit_01
  FOR EACH ROW EXECUTE FUNCTION forbid_biz_time_change('extime');

-- ---------------------------------------------------------------------------
-- 3) Publication（8 张 ODS 表；轨迹走 Outbox，不在 publication 内）
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'search_sync_v2_pub') THEN
    CREATE PUBLICATION search_sync_v2_pub FOR TABLE
      ods_rt_szdn_snapshot_flow_addcode,
      ods_rt_szdn_snapshot_flow_provcapture_addcode,
      ods_rt_szdn_snapshot_flow_stationcapture_addcode,
      ods_cxzt_fwqclls,
      ods_szdn_province_border_vehicle_weight_newstructure,
      ods_lwzxsfsj_fee_records_01,
      ods_lwzxsfsj_fee_station_enter_01,
      ods_lwzxsfsj_fee_station_exit_01;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 3.5) 逻辑复制槽：**必须由 DBA 预建**
--
-- 为什么不让 Debezium 自建：PG connector 在 slot 不存在时会自己
-- CREATE_REPLICATION_SLOT，且从**当前 LSN** 开始 —— backfill 期间（可能几小时）的变更
-- 全部静默丢失，日志里只有一行 "Creating replication slot"，没有任何告警。
-- `publication.autocreate.mode=disabled` 只管 publication，管不住 slot。
--
-- 预建槽的第二个好处：从建槽这一刻起 WAL 就开始保留，capture 晚几分钟启动也不丢。
-- 代价：capture 长期不启动会让 WAL 堆积，上限由 max_slot_wal_keep_size（见第 6 段）控制。
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_replication_slots WHERE slot_name = 'car_monit_search_sync_v2') THEN
    BEGIN
      PERFORM pg_create_logical_replication_slot('car_monit_search_sync_v2', 'pgoutput');
      RAISE NOTICE '已创建逻辑复制槽 car_monit_search_sync_v2（pgoutput）';
    EXCEPTION WHEN OTHERS THEN
      -- 老内核/未开逻辑解码（GaussDB 部分版本）建不了槽。这里**降级为 WARNING 而不是让整个脚本失败**：
      -- 这类环境只能走 Outbox-only（§17.B 的回退路径），publication/触发器/账号仍然需要建。
      -- 但必须显式告警：没有槽就没有 CDC 腿，别让人以为已经建好了。
      RAISE WARNING '创建逻辑复制槽失败（%），本实例只能走 Outbox-only：%', SQLERRM, '见 Spec §17.B';
    END;
  ELSE
    RAISE NOTICE '逻辑复制槽 car_monit_search_sync_v2 已存在，跳过';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 4) 复制账号（最小权限：只读 + REPLICATION）
--    生产请改成强密码，并通过环境变量注入 Debezium，不要写进仓库。
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'cdc_reader') THEN
    CREATE ROLE cdc_reader LOGIN REPLICATION PASSWORD 'cdc_reader';
  END IF;
END $$;
GRANT USAGE ON SCHEMA jl_data01 TO cdc_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA jl_data01 TO cdc_reader;

-- ---------------------------------------------------------------------------
-- 5) 模拟器审计表（mutate 的安全闸门：表不存在则拒绝执行）
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS sim_change_log (
  "id" bigserial PRIMARY KEY,
  "table_name" varchar(64) NOT NULL,
  "pk" varchar(100) NOT NULL,
  "op" varchar(8) NOT NULL,
  "detail" jsonb,
  "created_at" timestamp(6) NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_sim_change_log_created ON sim_change_log ("created_at");
COMMENT ON TABLE sim_change_log IS '变更模拟审计：每次 DML 一行，供 A2 对账与排障';

-- ---------------------------------------------------------------------------
-- 6) 槽位保护：超限 PG 会直接作废 slot（wal_status=lost），不是背压。
--    16GB ≈ 4.4 小时 @1MB/s。GaussDB 老内核无此 GUC 时，跳过本段并在监控侧兜底。
-- ---------------------------------------------------------------------------
ALTER SYSTEM SET max_slot_wal_keep_size = '16GB';
SELECT pg_reload_conf();

-- ---------------------------------------------------------------------------
-- 7) 校验：必须查索引结构，不能只看 relreplident
-- ---------------------------------------------------------------------------
-- SELECT c.relname, c.relreplident, i.indisunique, i.indpred IS NULL AS not_partial,
--        i.indexprs IS NULL AS not_expr, a.attnotnull
-- FROM pg_class c
-- JOIN pg_index i ON i.indrelid = c.oid
-- JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = i.indkey[0]
-- JOIN pg_namespace n ON n.oid = c.relnamespace
-- WHERE n.nspname = 'jl_data01'
--   AND c.relname IN ('ods_rt_szdn_snapshot_flow_addcode', 'ods_lwzxsfsj_fee_records_01',
--                     'ods_rt_szdn_snapshot_flow_provcapture_addcode',
--                     'ods_rt_szdn_snapshot_flow_stationcapture_addcode',
--                     'ods_lwzxsfsj_fee_station_enter_01', 'ods_lwzxsfsj_fee_station_exit_01',
--                     'ods_cxzt_fwqclls');
-- 期望：relreplident='i'，indisunique=t，not_partial=t，not_expr=t，attnotnull=t

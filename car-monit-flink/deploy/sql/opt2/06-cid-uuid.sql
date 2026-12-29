-- ============================================================================
-- 06 号迁移：轨迹 cid bytea(16) → uuid（68 号 §6 P0-1）
-- 依据：docs/flink/67-车辆轨迹标识分区与版本设计终版-20261228.md §2.4
--       docs/flink/68-67号设计独立审核与优化落地-20261228.md §6
--
-- 背景：05-identity-v3.sql 只做 additive 迁移（版本列 / patch / anchor / v3 解码），
--       zdata_trail_fitting.cid 仍是 bytea(16)，与收费三表 / patch / anchor 的 uuid 形态分叉。
-- 本脚本做非 additive 迁移：把 cid 就地转为 uuid，并提供双形态兼容函数 + 旧读视图。
-- 幂等：可重复执行（判 information_schema 列类型）。
-- 生产提示：ALTER COLUMN TYPE 会重写全表并持有 ACCESS EXCLUSIVE 锁，
--           2 亿行表请按 deploy/repro/06_online_cid_migration.sh 的在线步骤执行
--           （新增列 → 分批回填 → 建唯一索引 → 短暂切列）。
-- ============================================================================
SET search_path TO jl_data01;

-- 迁移记录表（P2-11 校验脚本据此判断已应用的迁移）
CREATE TABLE IF NOT EXISTS jl_data01.schema_migration_log (
  version    varchar(32) PRIMARY KEY,
  applied_at timestamp(6) NOT NULL DEFAULT now(),
  note       varchar(200)
);

-- ---------------------------------------------------------------------------
-- 1) 双形态兼容函数：同一 SQL 在 cid 为 bytea / uuid 时都能取到 32 位 hex 文本
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION jl_data01.trail_cid_hex(p_cid bytea) RETURNS text
  LANGUAGE sql IMMUTABLE STRICT AS $$ SELECT encode(p_cid, 'hex') $$;

CREATE OR REPLACE FUNCTION jl_data01.trail_cid_hex(p_cid uuid) RETURNS text
  LANGUAGE sql IMMUTABLE STRICT AS $$ SELECT replace(p_cid::text, '-', '') $$;

CREATE OR REPLACE FUNCTION jl_data01.trail_cid_uuid(p_cid bytea) RETURNS uuid
  LANGUAGE sql IMMUTABLE STRICT AS $$ SELECT encode(p_cid, 'hex')::uuid $$;

CREATE OR REPLACE FUNCTION jl_data01.trail_cid_bytea(p_cid uuid) RETURNS bytea
  LANGUAGE sql IMMUTABLE STRICT AS $$ SELECT decode(replace(p_cid::text, '-', ''), 'hex') $$;

-- ---------------------------------------------------------------------------
-- 2) 列类型迁移（幂等）：bytea → uuid，值语义不变（同一 128 位，只是展示形态）
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'jl_data01' AND table_name = 'zdata_trail_fitting'
               AND column_name = 'cid' AND udt_name = 'bytea') THEN
    ALTER TABLE jl_data01.zdata_trail_fitting
      ALTER COLUMN cid TYPE uuid USING encode(cid, 'hex')::uuid;
  END IF;
END $$;

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.cid IS
  '轨迹唯一标识 uuid（md5(plateKey|最早点sourceKey) 的 128 位；首次发布后冻结，见 67/68 号）';

-- ---------------------------------------------------------------------------
-- 3) 旧读视图：给仍按 bytea 读取的离线任务/报表过渡（等价于迁移前的列形态）
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW jl_data01.zdata_trail_fitting_legacy_cid AS
SELECT big_id, extime, entime, en_station_id, ex_station_id, en_lane_id, ex_lane_id,
       en_axle_count, en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type,
       en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin,
       decode(replace(cid::text, '-', ''), 'hex') AS cid, version_no, updated_at
FROM jl_data01.zdata_trail_fitting;

COMMENT ON VIEW jl_data01.zdata_trail_fitting_legacy_cid IS
  '兼容视图：把 cid 以迁移前的 bytea(16) 形态暴露，供未改造的旧读者过渡使用';

-- ---------------------------------------------------------------------------
-- 4) 记录迁移
-- ---------------------------------------------------------------------------
INSERT INTO jl_data01.schema_migration_log (version, note)
VALUES ('06-cid-uuid', 'trail.cid bytea→uuid + 双形态函数 + legacy 读视图')
ON CONFLICT (version) DO NOTHING;

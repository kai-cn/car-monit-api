-- ============================================================================
-- 05_migration_verify.sql —— 67/68 号迁移后校验（P2-11）
--
-- 用途：在已应用 01~07（以及可选 08 切读）的库上执行，输出逐项 PASS/FAIL；
--       任一项 FAIL 时脚本抛异常（psql -v ON_ERROR_STOP=1 返回非 0），
--       可直接作为 CI 门禁（flink-ci.yml 的 pg-migration-gate）与生产迁移后验收。
--
-- 用法：
--   psql "$PG" -v ON_ERROR_STOP=1 -f 05_migration_verify.sql
--   （脚本按 jl_data01 编写；验收库为 jl_identity 时 sed 's/jl_data01/jl_identity/g' 后执行）
--
-- 口径（切读前/切读后都适用）：
--   - 结构不变量：cid 已为 uuid、v3 为分区表且有 DEFAULT 分区、cid 索引存在；
--   - 数据不变量：v3 无 DEFAULT 分区行（分区键覆盖完整）、无 cid 重复、
--                 读路径与 v3 行数一致、codec 版本字节只允许 v2/v3；
--   - 对象不变量：05/06/07/09 提供的 5 个函数全部存在（08 的 cutover/rollback 在切读时创建）；
--   - 过程不变量：schema_migration_log 记录了 06/07 两次迁移。
-- ============================================================================
\pset pager off
\set ON_ERROR_STOP on

DROP TABLE IF EXISTS _mig_check;
CREATE TEMP TABLE _mig_check (seq serial, name text, ok boolean, detail text);

-- 目标关系解析：切读前 v3=zdata_trail_fitting_v3 / v1=zdata_trail_fitting；
-- 切读后（08 重命名）v3=zdata_trail_fitting / v1=zdata_trail_fitting_v1
DROP TABLE IF EXISTS _mig_target;
CREATE TEMP TABLE _mig_target (role text PRIMARY KEY, relname text, relkind "char");
INSERT INTO _mig_target(role, relname, relkind)
SELECT 'v3',
       CASE WHEN EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                         WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_v3')
            THEN 'zdata_trail_fitting_v3' ELSE 'zdata_trail_fitting' END,
       NULL;
INSERT INTO _mig_target(role, relname, relkind)
SELECT 'v1',
       CASE WHEN EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                         WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_v1')
            THEN 'zdata_trail_fitting_v1' ELSE 'zdata_trail_fitting' END,
       NULL;
UPDATE _mig_target t SET relkind = c.relkind
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'jl_data01' AND c.relname = t.relname;

DO $$
DECLARE r record;
BEGIN
  DROP VIEW IF EXISTS _v3;
  DROP VIEW IF EXISTS _v1;
  FOR r IN SELECT role, relname FROM _mig_target LOOP
    EXECUTE format('CREATE TEMP VIEW _%s AS SELECT * FROM jl_data01.%I', r.role, r.relname);
  END LOOP;
END $$;

-- 1) cid 类型：读路径表与 v3 表都必须是 uuid
INSERT INTO _mig_check(name, ok, detail)
SELECT 'cid_type_read_path',
       coalesce(bool_and(udt_name = 'uuid'), false),
       'rel=' || (SELECT relname FROM _mig_target WHERE role = 'v1')
       || ', actual=' || coalesce(string_agg(distinct udt_name, ','), 'missing')
FROM information_schema.columns
WHERE table_schema = 'jl_data01'
  AND table_name = (SELECT relname FROM _mig_target WHERE role = 'v1')
  AND column_name = 'cid';

INSERT INTO _mig_check(name, ok, detail)
SELECT 'cid_type_v3',
       coalesce(bool_and(udt_name = 'uuid'), false),
       'rel=' || (SELECT relname FROM _mig_target WHERE role = 'v3')
       || ', actual=' || coalesce(string_agg(distinct udt_name, ','), 'missing')
FROM information_schema.columns
WHERE table_schema = 'jl_data01'
  AND table_name = (SELECT relname FROM _mig_target WHERE role = 'v3')
  AND column_name = 'cid';

-- 2) 无 bytea 形态 cid 残留（保留 *_legacy_cid 备份视图/表不算）
INSERT INTO _mig_check(name, ok, detail)
SELECT 'no_bytea_cid_columns',
       count(*) = 0,
       coalesce(string_agg(table_name || '.' || column_name, ','), 'none')
FROM information_schema.columns
WHERE table_schema = 'jl_data01' AND column_name = 'cid' AND udt_name = 'bytea'
  AND table_name NOT LIKE '%_legacy_cid%' AND table_name NOT LIKE '%_bak%';

-- 3) v3 为分区表（relkind=p）且存在 DEFAULT 分区
INSERT INTO _mig_check(name, ok, detail)
SELECT 'v3_is_partitioned',
       coalesce(max(CASE WHEN relkind = 'p' THEN 1 ELSE 0 END), 0) = 1,
       'rel=' || (SELECT relname FROM _mig_target WHERE role = 'v3')
       || ', relkind=' || coalesce(max(relkind::text), 'missing')
FROM _mig_target WHERE role = 'v3';

INSERT INTO _mig_check(name, ok, detail)
SELECT 'v3_default_partition_exists',
       count(*) > 0,
       'partitions=' || count(*)
FROM pg_inherits i
JOIN pg_class child ON child.oid = i.inhrelid
JOIN pg_class parent ON parent.oid = i.inhparent
JOIN pg_namespace n ON n.oid = parent.relnamespace
WHERE n.nspname = 'jl_data01'
  AND parent.relname = (SELECT relname FROM _mig_target WHERE role = 'v3')
  AND pg_get_expr(child.relpartbound, child.oid) = 'DEFAULT';

-- 4) v3 无 DEFAULT 分区行（否则说明月分区维护漏建）
DO $$
DECLARE v3rel text; defrel text; cnt bigint;
BEGIN
  SELECT relname INTO v3rel FROM _mig_target WHERE role = 'v3';
  SELECT child.relname INTO defrel
  FROM pg_inherits i
  JOIN pg_class child ON child.oid = i.inhrelid
  JOIN pg_class parent ON parent.oid = i.inhparent
  JOIN pg_namespace n ON n.oid = parent.relnamespace
  WHERE n.nspname = 'jl_data01' AND parent.relname = v3rel
    AND pg_get_expr(child.relpartbound, child.oid) = 'DEFAULT'
  LIMIT 1;
  IF defrel IS NULL THEN
    INSERT INTO _mig_check(name, ok, detail)
    VALUES ('v3_no_rows_in_default_partition', false, 'no default partition on ' || v3rel);
  ELSE
    EXECUTE format('SELECT count(*) FROM jl_data01.%I', defrel) INTO cnt;
    INSERT INTO _mig_check(name, ok, detail)
    VALUES ('v3_no_rows_in_default_partition', cnt = 0, 'rows_in_default=' || cnt || ' (' || defrel || ')');
  END IF;
END $$;

-- 5) v3 cid 索引存在且无重复 cid
INSERT INTO _mig_check(name, ok, detail)
SELECT 'v3_cid_index',
       count(*) > 0,
       'indexes=' || coalesce(string_agg(indexname, ','), 'none')
FROM pg_indexes
WHERE schemaname = 'jl_data01'
  AND tablename = (SELECT relname FROM _mig_target WHERE role = 'v3')
  AND indexdef LIKE 'CREATE %INDEX%cid%';

INSERT INTO _mig_check(name, ok, detail)
SELECT 'v3_no_duplicate_cid',
       count(*) = 0,
       'dup_cid=' || count(*)
FROM (SELECT cid FROM _v3 GROUP BY cid HAVING count(*) > 1) d;

-- 6) 读路径（v1 表或切读后的当前表）与 v3 行数一致
INSERT INTO _mig_check(name, ok, detail)
SELECT 'read_path_row_count',
       (SELECT count(*) FROM _v1) = (SELECT count(*) FROM _v3),
       'v1=' || (SELECT count(*) FROM _v1) || ', v3=' || (SELECT count(*) FROM _v3);

-- 7) 轨迹点 codec 版本字节只允许 v2(2) / v3(3)
INSERT INTO _mig_check(name, ok, detail)
SELECT 'trailpoints_codec_version',
       coalesce(bool_and(get_byte(trailpoints_bin, 0) IN (2, 3)), true),
       'v2=' || count(*) FILTER (WHERE get_byte(trailpoints_bin, 0) = 2)
       || ', v3=' || count(*) FILTER (WHERE get_byte(trailpoints_bin, 0) = 3)
       || ', other=' || count(*) FILTER (WHERE get_byte(trailpoints_bin, 0) NOT IN (2, 3))
FROM _v3
WHERE trailpoints_bin IS NOT NULL;

-- 8) 版本管理：version_no 合法；patch / anchor 表就绪
INSERT INTO _mig_check(name, ok, detail)
SELECT 'version_no_valid',
       count(*) FILTER (WHERE version_no IS NULL OR version_no < 1) = 0,
       'rows=' || count(*) || ', max_version=' || coalesce(max(version_no), 0)
FROM _v3;

INSERT INTO _mig_check(name, ok, detail)
SELECT 'patch_table_ready',
       count(*) > 0,
       'patch_columns=' || count(*)
FROM information_schema.columns
WHERE table_schema = 'jl_data01' AND table_name = 'zdata_trail_fitting_patch';

INSERT INTO _mig_check(name, ok, detail)
SELECT 'anchor_table_ready',
       count(*) > 0,
       'anchor_columns=' || count(*)
FROM information_schema.columns
WHERE table_schema = 'jl_data01' AND table_name = 'zdata_trail_cid_anchor';

-- 9) 函数对象齐备（05/06/07 的入口）
INSERT INTO _mig_check(name, ok, detail)
SELECT 'required_functions',
       count(*) = 5,
       'found=' || count(*) || ' (' || coalesce(string_agg(p.proname, ',' ORDER BY p.proname), '') || ')'
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'jl_data01'
  AND p.proname IN ('opt2_trailpoints_json', 'opt2_v2_uvarint', 'ensure_trail_v3_partition_month',
                    'backfill_trail_v3', 'opt2_int2ip');

-- 10) 迁移日志：06/07 各有一条记录
INSERT INTO _mig_check(name, ok, detail)
SELECT 'migration_log_complete',
       count(*) FILTER (WHERE version IN ('06-cid-uuid', '07-trail-v3')) = 2,
       'versions=' || coalesce((SELECT string_agg(DISTINCT version::text, ',' ORDER BY version::text)
                                FROM jl_data01.schema_migration_log), 'none')
FROM jl_data01.schema_migration_log;

-- 报告
SELECT seq, name, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS verdict, detail
FROM _mig_check ORDER BY seq;

-- 门禁：任一 FAIL 抛异常（psql 退出码非 0）
DO $$
DECLARE bad integer;
BEGIN
  SELECT count(*) INTO bad FROM _mig_check WHERE NOT ok;
  IF bad > 0 THEN
    RAISE EXCEPTION 'migration verify failed: % check(s) FAIL', bad;
  END IF;
END $$;

-- ============================================================================
-- 08 号迁移：v3 切读（校验 + 重命名切换 + 回滚），68 号 §6 P0-2
--
-- 前置：07 已建 v3 表；存量已回填（SELECT jl_data01.backfill_trail_v3(1)）；
--       作业已开双写（sink.trail.v3.enabled=true）跑过一个完整发布周期。
-- 切读做法：把旧表改名为 zdata_trail_fitting_v1、v3 表改名为 zdata_trail_fitting，
--           所有读路径（API / ES 回填 / 离线）无需改 SQL 即切到 v3。
-- 回滚：SELECT jl_data01.rollback_trail_v3();
-- 幂等：已切读后重复执行不会重复改名。
-- ============================================================================
SET search_path TO jl_data01;

CREATE OR REPLACE FUNCTION jl_data01.ensure_trail_partition_v3_current(p_month date) RETURNS void AS $$
DECLARE
  v_start date := date_trunc('month', p_month)::date;
  v_end   date := (date_trunc('month', p_month) + interval '1 month')::date;
  part_name text := 'zdata_trail_fitting_v3_p' || to_char(v_start, 'YYYYMM');
BEGIN
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'jl_data01' AND c.relname = part_name) THEN
    RETURN;
  END IF;
  EXECUTE format(
    'CREATE TABLE jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)',
    part_name, v_start::timestamp, v_end::timestamp);
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION jl_data01.cutover_trail_v3() RETURNS void AS $$
DECLARE
  v1_cnt bigint;
  v3_cnt bigint;
  v_diff bigint;
  v1_sum numeric;
  v3_sum numeric;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_v1') THEN
    RAISE NOTICE '已切读到 v3（zdata_trail_fitting_v1 存在），跳过';
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                 WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_v3') THEN
    RAISE EXCEPTION '缺少 zdata_trail_fitting_v3，请先执行 07-trail-v3.sql';
  END IF;

  SELECT count(*),
         sum(hashtext(cid::text || '|' || coalesce(point_count, 0) || '|' || coalesce(version_no, 1)
                      || '|' || coalesce(md5(trailpoints_bin), '')))
    INTO v1_cnt, v1_sum FROM jl_data01.zdata_trail_fitting;
  SELECT count(*),
         sum(hashtext(cid::text || '|' || coalesce(point_count, 0) || '|' || coalesce(version_no, 1)
                      || '|' || coalesce(md5(trailpoints_bin), '')))
    INTO v3_cnt, v3_sum FROM jl_data01.zdata_trail_fitting_v3;

  IF v1_cnt <> v3_cnt OR coalesce(v1_sum, 0) <> coalesce(v3_sum, 0) THEN
    RAISE EXCEPTION '切读前校验失败：v1 行数=% 校验和=%，v3 行数=% 校验和=%（先执行 backfill_trail_v3 并确认双写周期）',
      v1_cnt, v1_sum, v3_cnt, v3_sum;
  END IF;

  SELECT count(*) INTO v_diff FROM (
    (SELECT cid FROM jl_data01.zdata_trail_fitting EXCEPT SELECT cid FROM jl_data01.zdata_trail_fitting_v3)
    UNION ALL
    (SELECT cid FROM jl_data01.zdata_trail_fitting_v3 EXCEPT SELECT cid FROM jl_data01.zdata_trail_fitting)
  ) d;
  IF v_diff > 0 THEN
    RAISE EXCEPTION '切读前校验失败：两表 cid 集合差异 % 条', v_diff;
  END IF;

  ALTER TABLE jl_data01.zdata_trail_fitting RENAME TO zdata_trail_fitting_v1;
  ALTER TABLE jl_data01.zdata_trail_fitting_v3 RENAME TO zdata_trail_fitting;
  -- 分区维护函数切到 v3 分区命名（与旧表残留的 zdata_trail_fitting_pYYYYMM 不冲突）
  EXECUTE 'CREATE OR REPLACE FUNCTION jl_data01.ensure_trail_partition_month(p_month date) RETURNS void AS $f$ '
       || 'DECLARE v_start date := date_trunc(''month'', p_month)::date; '
       || 'v_end date := (date_trunc(''month'', p_month) + interval ''1 month'')::date; '
       || 'part_name text := ''zdata_trail_fitting_v3_p'' || to_char(v_start, ''YYYYMM''); '
       || 'BEGIN IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace '
       || 'WHERE n.nspname = ''jl_data01'' AND c.relname = part_name) THEN RETURN; END IF; '
       || 'EXECUTE format(''CREATE TABLE jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)'', '
       || 'part_name, v_start::timestamp, v_end::timestamp); END; $f$ LANGUAGE plpgsql';
  INSERT INTO jl_data01.schema_migration_log (version, note)
  VALUES ('08-cutover-v3', '切读 v3：旧表→zdata_trail_fitting_v1，v3→zdata_trail_fitting（已校验行数/校验和/cid 集合）')
  ON CONFLICT (version) DO NOTHING;
  RAISE NOTICE '切读完成：行数=% 校验和=%', v3_cnt, v3_sum;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION jl_data01.rollback_trail_v3() RETURNS void AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                 WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_v1') THEN
    RAISE NOTICE '当前未切读到 v3，无需回滚';
    RETURN;
  END IF;
  ALTER TABLE jl_data01.zdata_trail_fitting RENAME TO zdata_trail_fitting_v3;
  ALTER TABLE jl_data01.zdata_trail_fitting_v1 RENAME TO zdata_trail_fitting;
  EXECUTE 'CREATE OR REPLACE FUNCTION jl_data01.ensure_trail_partition_month(p_month date) RETURNS void AS $f$ '
       || 'DECLARE v_start date := date_trunc(''month'', p_month)::date; '
       || 'v_end date := (date_trunc(''month'', p_month) + interval ''1 month'')::date; '
       || 'part_name text := ''zdata_trail_fitting_p'' || to_char(v_start, ''YYYYMM''); '
       || 'BEGIN IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace '
       || 'WHERE n.nspname = ''jl_data01'' AND c.relname = part_name) THEN RETURN; END IF; '
       || 'EXECUTE format(''CREATE TABLE jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)'', '
       || 'part_name, v_start::timestamp, v_end::timestamp); END; $f$ LANGUAGE plpgsql';
  DELETE FROM jl_data01.schema_migration_log WHERE version = '08-cutover-v3';
  RAISE NOTICE '已回滚到 v1（zdata_trail_fitting）';
END;
$$ LANGUAGE plpgsql;

-- 执行切读（校验不通过会抛异常中止，不会留下半切状态）
SELECT jl_data01.cutover_trail_v3();

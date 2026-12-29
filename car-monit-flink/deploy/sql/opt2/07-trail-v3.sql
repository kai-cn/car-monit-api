-- ============================================================================
-- 07 号迁移：v3 轨迹表（entime 月分区 + cid uuid）与存量回填（68 号 §6 P0-2）
-- 依据：docs/flink/67-车辆轨迹标识分区与版本设计终版-20261228.md §2.2/§2.3
--       docs/flink/68-67号设计独立审核与优化落地-20261228.md §6
--
-- 目的：把「按 extime 月分区」的当前表换成「按 entime 月分区」的 v3 表，
--       解决 extime 漂移（补点/回填）导致轨迹跨月迁移、DELETE 打不到旧分区的根因。
-- 流程：07 建表 + 回填 → 作业开 sink.trail.v3.enabled=true 双写 → 08 校验后切读（重命名）→
--       关掉双写开关；回滚用 08 里的 rollback_trail_v3()。
-- 幂等：可重复执行。
-- ============================================================================
SET search_path TO jl_data01;

-- ---------------------------------------------------------------------------
-- 1) v3 当前表：列与当前表一致，分区键改为 entime，cid 为 uuid 且非空
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_v3 (
  big_id            bigint       NOT NULL,
  entime            timestamp(6) NOT NULL,
  extime            timestamp(6),
  en_station_id     smallint,
  ex_station_id     smallint,
  en_lane_id        smallint,
  ex_lane_id        smallint,
  en_axle_count     smallint,
  en_vehicle_class  smallint,
  ex_vehicle_class  smallint,
  en_vehicle_type   smallint,
  ex_vehicle_type   smallint,
  en_weight         integer,
  ex_weight         integer,
  trail_type        smallint,
  point_count       smallint,
  plate             varchar(16),
  trailpoints_bin   bytea,
  cid               uuid         NOT NULL,
  version_no        smallint     NOT NULL DEFAULT 1,
  updated_at        timestamp(6),
  PRIMARY KEY (cid, entime)
) PARTITION BY RANGE (entime);

COMMENT ON TABLE jl_data01.zdata_trail_fitting_v3 IS
  '轨迹当前表 v3：按 entime 月分区（消除 extime 漂移导致的跨月删除），cid uuid 主键成分';

-- cid 唯一性由 Sink 的「先删后插」保证（PG 分区表的唯一索引必须包含分区键 entime，不能单独建在 cid 上）
CREATE INDEX IF NOT EXISTS ix_trail_v3_cid ON jl_data01.zdata_trail_fitting_v3 (cid);
CREATE INDEX IF NOT EXISTS ix_trail_v3_extime ON jl_data01.zdata_trail_fitting_v3 (extime);
CREATE INDEX IF NOT EXISTS ix_trail_v3_plate_extime ON jl_data01.zdata_trail_fitting_v3 (plate, extime);

-- ---------------------------------------------------------------------------
-- 2) 月分区维护
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION jl_data01.ensure_trail_v3_partition_month(p_month date) RETURNS void AS $$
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
    'CREATE TABLE jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting_v3 FOR VALUES FROM (%L) TO (%L)',
    part_name, v_start::timestamp, v_end::timestamp);
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION jl_data01.ensure_trail_v3_partition_default() RETURNS void AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                 WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_v3_pdefault') THEN
    CREATE TABLE jl_data01.zdata_trail_fitting_v3_pdefault
      PARTITION OF jl_data01.zdata_trail_fitting_v3 DEFAULT;
  END IF;
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------------
-- 3) 存量回填：按天分批 INSERT ... ON CONFLICT DO NOTHING（幂等、可断点续跑）
--    返回本次新增行数；已回填过的分区再次执行不会重复写入。
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION jl_data01.backfill_trail_v3(p_days int DEFAULT 1) RETURNS bigint AS $$
DECLARE
  v_min timestamp(6);
  v_max timestamp(6);
  v_cur timestamp(6);
  v_n bigint;
  v_total bigint := 0;
BEGIN
  SELECT min(COALESCE(entime, extime)), max(COALESCE(entime, extime))
    INTO v_min, v_max FROM jl_data01.zdata_trail_fitting;
  IF v_min IS NULL THEN
    RETURN 0;
  END IF;
  v_cur := date_trunc('day', v_min);
  WHILE v_cur <= v_max LOOP
    PERFORM jl_data01.ensure_trail_v3_partition_month(v_cur::date);
    INSERT INTO jl_data01.zdata_trail_fitting_v3 (
      big_id, entime, extime, en_station_id, ex_station_id, en_lane_id, ex_lane_id,
      en_axle_count, en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type,
      en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin, cid,
      version_no, updated_at)
    SELECT big_id, COALESCE(entime, extime), extime, en_station_id, ex_station_id, en_lane_id, ex_lane_id,
           en_axle_count, en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type,
           en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin, cid,
           version_no, updated_at
      FROM jl_data01.zdata_trail_fitting
     WHERE COALESCE(entime, extime) >= v_cur
       AND COALESCE(entime, extime) <  v_cur + (p_days || ' day')::interval
    ON CONFLICT (cid, entime) DO NOTHING;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_total := v_total + v_n;
    v_cur := v_cur + (p_days || ' day')::interval;
  END LOOP;
  RETURN v_total;
END;
$$ LANGUAGE plpgsql;

-- 预建现有数据覆盖的月份 + 当月前后各 1 个月
DO $$
DECLARE m date;
BEGIN
  FOR m IN SELECT generate_series(date_trunc('month', current_date - interval '1 month')::date,
                                  date_trunc('month', current_date + interval '1 month')::date,
                                  interval '1 month')::date
  LOOP
    PERFORM jl_data01.ensure_trail_v3_partition_month(m);
  END LOOP;
  PERFORM jl_data01.ensure_trail_v3_partition_default();
END $$;

INSERT INTO jl_data01.schema_migration_log (version, note)
VALUES ('07-trail-v3', 'zdata_trail_fitting_v3（entime 月分区）+ 回填函数 backfill_trail_v3')
ON CONFLICT (version) DO NOTHING;

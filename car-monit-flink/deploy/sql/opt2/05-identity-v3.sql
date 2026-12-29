-- ============================================================================
-- 67 号设计落地：标识契约（cid/datauuid/pointUuid）+ codec v3 + 版本管理
-- 依据：docs/flink/67-车辆轨迹标识分区与版本设计终版-20261228.md
--       docs/flink/68-67号设计独立审核与优化落地-20261228.md
--
-- 幂等：可重复执行（ADD COLUMN IF NOT EXISTS / CREATE ... IF NOT EXISTS /
--       CREATE OR REPLACE FUNCTION / DO $$ 判存在）。
-- ============================================================================
SET search_path TO jl_data01;

-- ---------------------------------------------------------------------------
-- 1) 收费三表 cid uuid（fee_records 的 legacy cid varchar 先改名 cid_legacy 再回填）
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  -- 1.1 fee_records：varchar cid -> cid_legacy，新增 cid uuid 并回填 32hex
  IF EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'jl_data01'
        AND table_name = 'ods_lwzxsfsj_fee_records_01'
        AND column_name = 'cid' AND data_type <> 'uuid') THEN
    ALTER TABLE jl_data01.ods_lwzxsfsj_fee_records_01 RENAME COLUMN cid TO cid_legacy;
  END IF;
  IF NOT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'jl_data01'
        AND table_name = 'ods_lwzxsfsj_fee_records_01' AND column_name = 'cid') THEN
    ALTER TABLE jl_data01.ods_lwzxsfsj_fee_records_01 ADD COLUMN cid uuid;
  END IF;
  IF EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'jl_data01'
        AND table_name = 'ods_lwzxsfsj_fee_records_01' AND column_name = 'cid_legacy') THEN
    EXECUTE 'UPDATE jl_data01.ods_lwzxsfsj_fee_records_01
                SET cid = cid_legacy::uuid
              WHERE cid IS NULL AND cid_legacy ~ ''^[0-9a-fA-F]{32}$''';
  END IF;

  -- 1.2 enter / exit：新增 cid uuid
  IF NOT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'jl_data01'
        AND table_name = 'ods_lwzxsfsj_fee_station_enter_01' AND column_name = 'cid') THEN
    ALTER TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_01 ADD COLUMN cid uuid;
  END IF;
  IF NOT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'jl_data01'
        AND table_name = 'ods_lwzxsfsj_fee_station_exit_01' AND column_name = 'cid') THEN
    ALTER TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_01 ADD COLUMN cid uuid;
  END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_fee_cid
  ON jl_data01.ods_lwzxsfsj_fee_records_01 (cid) WHERE cid IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_enter_cid
  ON jl_data01.ods_lwzxsfsj_fee_station_enter_01 (cid) WHERE cid IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_exit_cid
  ON jl_data01.ods_lwzxsfsj_fee_station_exit_01 (cid) WHERE cid IS NOT NULL;

-- 抓拍五表 datauuid 唯一索引（部分已有，缺的补上；允许 NULL）
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_prov_datauuid
  ON jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode (datauuid) WHERE datauuid IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_station_datauuid
  ON jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode (datauuid) WHERE datauuid IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_weight_datauuid
  ON jl_data01.ods_szdn_province_border_vehicle_weight_newstructure (datauuid) WHERE datauuid IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_service_datauuid
  ON jl_data01.ods_cxzt_fwqclls (datauuid) WHERE datauuid IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 2) 轨迹当前表：big_id 对齐 + 版本列
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'jl_data01'
        AND table_name = 'zdata_trail_fitting' AND column_name = 'big_id') THEN
    ALTER TABLE jl_data01.zdata_trail_fitting ADD COLUMN big_id bigint;
  END IF;
END $$;

ALTER TABLE jl_data01.zdata_trail_fitting ADD COLUMN IF NOT EXISTS version_no smallint NOT NULL DEFAULT 1;
ALTER TABLE jl_data01.zdata_trail_fitting ADD COLUMN IF NOT EXISTS updated_at timestamp(6);

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.version_no IS '轨迹版本号：首次发布=1，补点/回填每次 +1；重放不递增';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting.updated_at IS '当前版本写入时间（version_no 递增时更新）';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting.cid IS '轨迹唯一标识 uuid（md5(plateKey|最早点sourceKey)，首次发布后冻结）';

-- ---------------------------------------------------------------------------
-- 3) 版本增量表（PG 合法：唯一键含分区键 created_at）
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_patch (
  cid           uuid         NOT NULL,
  version_no    integer      NOT NULL,
  created_at    timestamp(6) NOT NULL,
  reason        varchar(16)  NOT NULL,
  added_points  bytea        NOT NULL,
  removed_count smallint     NOT NULL,
  added_count   smallint     NOT NULL,
  PRIMARY KEY (cid, version_no, created_at)
) PARTITION BY RANGE (created_at);

COMMENT ON TABLE jl_data01.zdata_trail_fitting_patch IS
  '轨迹版本增量（补点审计）：added_points=codec v3 新增点；removed_count/added_count 为双向 delta';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch.reason IS 'LATE_POINT / BACKFILL；REPLAY 不产版本';

-- 月分区（当月及前后各 1 个月）+ DEFAULT 兜底
DO $$
DECLARE
  v_start date;
  v_end   date;
  v_name  text;
BEGIN
  FOR v_start IN SELECT generate_series(date_trunc('month', current_date - interval '1 month')::date,
                                        date_trunc('month', current_date + interval '1 month')::date,
                                        interval '1 month')::date
  LOOP
    v_end := (v_start + interval '1 month')::date;
    v_name := 'zdata_trail_fitting_patch_p' || to_char(v_start, 'YYYYMM');
    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                   WHERE n.nspname = 'jl_data01' AND c.relname = v_name) THEN
      EXECUTE format('CREATE TABLE jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting_patch FOR VALUES FROM (%L) TO (%L)',
                     v_name, v_start::timestamp, v_end::timestamp);
    END IF;
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                 WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_patch_pdefault') THEN
    CREATE TABLE jl_data01.zdata_trail_fitting_patch_pdefault
      PARTITION OF jl_data01.zdata_trail_fitting_patch DEFAULT;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 4) 锚点表：cid -> (extime_anchor, entime) 供 DELETE 分区裁剪
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_cid_anchor (
  cid           uuid PRIMARY KEY,
  extime_anchor timestamp(6) NOT NULL,
  entime        timestamp(6),
  plate         varchar(16),
  updated_at    timestamp(6)
);
COMMENT ON TABLE jl_data01.zdata_trail_cid_anchor IS
  '轨迹 cid 锚点：DELETE 时用 extime ∈ [extime_anchor-8d, extime_anchor+9d) 保证 extime 漂移也能命中旧行';

-- ---------------------------------------------------------------------------
-- 5) 轨迹分区维护函数（月分区为主口径，另保留按日建分区函数兼容迁移库）
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION jl_data01.ensure_trail_partition_month(p_month date) RETURNS void AS $$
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

CREATE OR REPLACE FUNCTION jl_data01.ensure_trail_partition(p_day date) RETURNS void AS $$
BEGIN
  PERFORM jl_data01.ensure_trail_partition_month(p_day);
END;
$$ LANGUAGE plpgsql;

-- 兼容按日分区的库（migrate_opt2.py 建的是日分区 pYYYYMMDD）：仅当该日分区不存在且无覆盖它的月分区时建
CREATE OR REPLACE FUNCTION jl_data01.ensure_trail_partition_day(p_day date) RETURNS void AS $$
DECLARE
  v_start timestamp := p_day::timestamp;
  v_end   timestamp := (p_day + 1)::timestamp;
  part_name text := 'zdata_trail_fitting_p' || to_char(p_day, 'YYYYMMDD');
BEGIN
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'jl_data01' AND c.relname = part_name) THEN
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_p' || to_char(p_day, 'YYYYMM')) THEN
    RETURN;
  END IF;
  EXECUTE format(
    'CREATE TABLE IF NOT EXISTS jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)',
    part_name, v_start, v_end);
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------------
-- 6) 轨迹点 JSON 解码：v2 + v3 双读（v3 输出 uuid36 pointUuid 与 8 态）
--    依赖的 varint 解码器在本脚本内自建，避免跨 schema 依赖（旧库只在 jl_data01 有）
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION jl_data01.opt2_v2_uvarint(p_bin bytea, p_off integer,
                                                     OUT val bigint, OUT next_off integer)
 RETURNS record
 LANGUAGE plpgsql
 IMMUTABLE STRICT
AS $function$
DECLARE
  off int := p_off;
  shift int := 0;
  b int;
  v bigint := 0;
BEGIN
  LOOP
    IF off >= octet_length(p_bin) THEN
      RAISE EXCEPTION 'truncated trailpoints v2 varint at offset %', off;
    END IF;
    b := get_byte(p_bin, off);
    off := off + 1;
    v := v | ((b & 127)::bigint << shift);
    EXIT WHEN (b & 128) = 0;
    shift := shift + 7;
    IF shift > 63 THEN
      RAISE EXCEPTION 'trailpoints v2 varint too long at offset %', p_off;
    END IF;
  END LOOP;
  val := v;
  next_off := off;
END;
$function$;

CREATE OR REPLACE FUNCTION jl_data01.opt2_trailpoints_json(p_bin bytea, p_plate text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
  ver int;
  n int;
  i int;
  off int;
  u bigint;
  dt bigint;
  t_ms bigint;
  prev_t bigint := NULL;
  lon bigint := 0;
  lat bigint := 0;
  prev_lon bigint := 0;
  prev_lat bigint := 0;
  dlon bigint;
  dlat bigint;
  loc bigint;
  spd int;
  packed int;
  flags int;
  direction int;
  sidx int;
  coord_missing boolean;
  pu_hex text;
  pu_uuid text;
  state_type text;
  loc_code text;
  loc_type int;
  loc_raw text;
  sec_code text;
  jb jsonb;
  out text[] := ARRAY[]::text[];
BEGIN
  IF p_bin IS NULL OR octet_length(p_bin) < 2 THEN
    RETURN '[]';
  END IF;
  ver := get_byte(p_bin, 0);
  IF ver NOT IN (2, 3) THEN
    RETURN '[]';
  END IF;
  n := get_byte(p_bin, 1);
  off := 2;
  FOR i IN 1..n LOOP
    SELECT val, next_off INTO u, off FROM jl_data01.opt2_v2_uvarint(p_bin, off);
    dt := CASE WHEN (u % 2) = 0 THEN u / 2 ELSE -((u + 1) / 2) END;
    t_ms := CASE WHEN prev_t IS NULL THEN dt ELSE prev_t + dt END;

    IF off + 16 > octet_length(p_bin) THEN
      RAISE EXCEPTION 'truncated trailpoints uuid at point %', i;
    END IF;
    pu_hex := encode(substring(p_bin from off + 1 for 16), 'hex');
    off := off + 16;

    SELECT val, next_off INTO loc, off FROM jl_data01.opt2_v2_uvarint(p_bin, off);
    SELECT val, next_off INTO u, off FROM jl_data01.opt2_v2_uvarint(p_bin, off);
    dlon := CASE WHEN (u % 2) = 0 THEN u / 2 ELSE -((u + 1) / 2) END;
    SELECT val, next_off INTO u, off FROM jl_data01.opt2_v2_uvarint(p_bin, off);
    dlat := CASE WHEN (u % 2) = 0 THEN u / 2 ELSE -((u + 1) / 2) END;

    IF prev_t IS NULL THEN
      lon := dlon;
      lat := dlat;
    ELSE
      lon := prev_lon + dlon;
      lat := prev_lat + dlat;
    END IF;

    IF off + 2 > octet_length(p_bin) THEN
      RAISE EXCEPTION 'truncated trailpoints tail at point %', i;
    END IF;
    spd := get_byte(p_bin, off);
    packed := get_byte(p_bin, off + 1);
    off := off + 2;

    IF ver = 3 THEN
      sidx := packed & 7;
      direction := (packed >> 3) & 3;
      flags := (packed >> 5) & 7;
      coord_missing := (flags & 1) <> 0;
    ELSE
      flags := (packed >> 4) & 3;
      direction := (packed >> 2) & 3;
      sidx := (packed & 3) | ((flags & 1) << 2);
      coord_missing := (flags & 2) <> 0;
    END IF;

    state_type := CASE sidx
      WHEN 0 THEN 'ZdTrails:FeeRecord'
      WHEN 1 THEN 'ZdTrails:GantryCapture'
      WHEN 2 THEN 'ZdTrails:StationCapture'
      WHEN 3 THEN 'ZdTrails:ProvCapture'
      WHEN 4 THEN 'ZdTrails:BorderWeighing'
      WHEN 5 THEN 'ZdTrails:ServiceAreaCapture'
      WHEN 6 THEN 'ZdTrails:FeeStationEnter'
      WHEN 7 THEN 'ZdTrails:FeeStationExit'
      ELSE 'ZdTrails:GantryCapture' END;

    loc_code := NULL;
    loc_type := NULL;
    loc_raw := NULL;
    sec_code := NULL;
    SELECT COALESCE(NULLIF(btrim(z.standard_code), ''), z.raw_code),
           CASE z.type WHEN 'gantry' THEN 1 WHEN 'toll' THEN 2 WHEN 'service' THEN 3 ELSE 9 END,
           s.section_code
      INTO loc_code, loc_type, sec_code
    FROM jl_data01.zdata_location_dict z
    LEFT JOIN jl_data01.ods_szdn_section s ON s.section_code = z.sectioncode
    WHERE z.id = loc
    LIMIT 1;

    IF loc_code IS NOT NULL THEN
      SELECT z.raw_code INTO loc_raw
      FROM jl_data01.zdata_location_dict z
      WHERE z.standard_code = loc_code AND z.raw_code IS NOT NULL
      ORDER BY CASE
        WHEN loc_type = 1 AND z.raw_code LIKE 'gantryip:%' THEN 0
        WHEN loc_type = 2 AND z.raw_code LIKE 'stationip:%' THEN 0
        WHEN loc_type = 3 AND z.raw_code LIKE 'serviceip:%' THEN 0
        ELSE 1 END, z.id
      LIMIT 1;
    END IF;
    IF loc_raw IS NULL THEN
      loc_raw := CASE loc_type
        WHEN 1 THEN 'gantry:' || loc_code
        WHEN 2 THEN 'station:' || loc_code
        ELSE COALESCE(loc_code, loc::text) END;
    END IF;

    IF ver = 3 THEN
      pu_uuid := substring(pu_hex from 1 for 8) || '-' || substring(pu_hex from 9 for 4) || '-'
              || substring(pu_hex from 13 for 4) || '-' || substring(pu_hex from 17 for 4) || '-'
              || substring(pu_hex from 21 for 12);
    ELSE
      pu_uuid := pu_hex;
    END IF;

    jb := jsonb_build_object(
      'captureTime', to_char(to_timestamp(t_ms / 1000.0) AT TIME ZONE 'Asia/Shanghai',
                            'YYYY-MM-DD"T"HH24:MI:SS.MS"+08:00"'),
      'stateType', state_type,
      'platenumber', p_plate,
      'locationId', COALESCE(loc_code, loc::text),
      'locationCode', loc_raw,
      'pointUuid', pu_uuid,
      'direction', direction
    );
    IF sec_code IS NOT NULL THEN
      jb := jb || jsonb_build_object('sectionCode', sec_code);
    END IF;
    IF NOT coord_missing THEN
      jb := jb || jsonb_build_object(
        'lon', to_char(lon / 1000000.0, 'FM999999990.000000'),
        'lat', to_char(lat / 1000000.0, 'FM999999990.000000'));
    END IF;
    IF spd <> 255 THEN
      jb := jb || jsonb_build_object('speed', spd);
    END IF;
    IF ver = 3 AND (flags & 2) <> 0 THEN
      jb := jb || jsonb_build_object('foldedKey', true);
    END IF;
    IF ver = 3 AND (flags & 4) <> 0 THEN
      jb := jb || jsonb_build_object('patch', true);
    END IF;
    out := array_append(out, jb::text);
    prev_t := t_ms;
    prev_lon := lon;
    prev_lat := lat;
  END LOOP;
  RETURN '[' || array_to_string(out, ',') || ']';
END;
$function$;

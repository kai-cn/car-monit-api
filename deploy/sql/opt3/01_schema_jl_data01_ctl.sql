-- 前置自定义类型与函数（来自 public schema，pg_dump 按 schema 过滤时不会导出，手工补齐以保证可独立回放）
CREATE OR REPLACE FUNCTION public.pg_systimestamp() RETURNS timestamp with time zone LANGUAGE sql AS $fn$ SELECT now() $fn$;
DO $pre$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typnamespace = 'public'::regnamespace AND typname = 'tinyint') THEN
        CREATE DOMAIN public.tinyint AS smallint;
    END IF;
END
$pre$;

--
-- PostgreSQL database dump
--

\restrict I0h5ASlBDaKd7IeFgBKn4UHy8uh0VDbFWdJaJhWG4LdKAYAbZVv8cpLxt6484Gp

-- Dumped from database version 18.7 (Debian 18.7-1.pgdg13+5)
-- Dumped by pg_dump version 18.7 (Debian 18.7-1.pgdg13+5)




SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: ctl; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA ctl;


--
-- Name: jl_data01; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA jl_data01;


--
-- Name: backfill_trail_v3(integer); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.backfill_trail_v3(p_days integer DEFAULT 1) RETURNS bigint
    LANGUAGE plpgsql
    AS $$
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
$$;


--
-- Name: cutover_trail_v3(); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.cutover_trail_v3() RETURNS void
    LANGUAGE plpgsql
    AS $_$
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
$_$;


--
-- Name: ensure_trail_partition(date); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.ensure_trail_partition(p_day date) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
  PERFORM jl_data01.ensure_trail_partition_month(p_day);
END;
$$;


--
-- Name: ensure_trail_partition_day(date); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.ensure_trail_partition_day(p_day date) RETURNS void
    LANGUAGE plpgsql
    AS $$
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
$$;


--
-- Name: ensure_trail_partition_month(date); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.ensure_trail_partition_month(p_month date) RETURNS void
    LANGUAGE plpgsql
    AS $$ DECLARE v_start date := date_trunc('month', p_month)::date; v_end date := (date_trunc('month', p_month) + interval '1 month')::date; part_name text := 'zdata_trail_fitting_v3_p' || to_char(v_start, 'YYYYMM'); BEGIN IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'jl_data01' AND c.relname = part_name) THEN RETURN; END IF; EXECUTE format('CREATE TABLE jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)', part_name, v_start::timestamp, v_end::timestamp); END; $$;


--
-- Name: ensure_trail_partition_v3_current(date); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.ensure_trail_partition_v3_current(p_month date) RETURNS void
    LANGUAGE plpgsql
    AS $$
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
$$;


--
-- Name: ensure_trail_v3_partition_default(); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.ensure_trail_v3_partition_default() RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                 WHERE n.nspname = 'jl_data01' AND c.relname = 'zdata_trail_fitting_v3_pdefault') THEN
    CREATE TABLE jl_data01.zdata_trail_fitting_v3_pdefault
      PARTITION OF jl_data01.zdata_trail_fitting_v3 DEFAULT;
  END IF;
END;
$$;


--
-- Name: ensure_trail_v3_partition_month(date); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.ensure_trail_v3_partition_month(p_month date) RETURNS void
    LANGUAGE plpgsql
    AS $$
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
$$;


--
-- Name: opt2_axle_array_json(bytea); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.opt2_axle_array_json(p_bin bytea) RETURNS text
    LANGUAGE plpgsql IMMUTABLE STRICT
    AS $$
DECLARE
  n int;
  i int;
  w int;
  parts text[] := ARRAY[]::text[];
BEGIN
  IF octet_length(p_bin) < 1 THEN
    RETURN '[]';
  END IF;
  n := get_byte(p_bin, 0);
  IF octet_length(p_bin) < 1 + 2 * n THEN
    RETURN '[]';
  END IF;
  FOR i IN 1..n LOOP
    w := get_byte(p_bin, 2 * i - 1) * 256 + get_byte(p_bin, 2 * i);
    parts := array_append(parts, format('{"axleNo":%s,"axleInfo":%s}', i, w));
  END LOOP;
  RETURN '[' || array_to_string(parts, ',') || ']';
END;
$$;


--
-- Name: opt2_hex2bigint(text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.opt2_hex2bigint(p text) RETURNS bigint
    LANGUAGE sql IMMUTABLE
    AS $_$
  SELECT CASE WHEN p IS NOT NULL AND p ~ '^[0-9A-Fa-f]+$' AND length(p) <= 12
              THEN ('x' || lpad(p, 12, '0'))::bit(48)::bigint END;
$_$;


--
-- Name: opt2_int2ip(integer); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.opt2_int2ip(p integer) RETURNS text
    LANGUAGE sql IMMUTABLE STRICT
    AS $$
  SELECT (((b >> 24) & 255)::text || '.' || ((b >> 16) & 255)::text || '.' ||
          ((b >> 8) & 255)::text || '.' || (b & 255)::text)
  FROM (SELECT (p::bigint & 4294967295)::bigint AS b) x;
$$;


--
-- Name: opt2_ip2int(text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.opt2_ip2int(p text) RETURNS integer
    LANGUAGE sql IMMUTABLE
    AS $_$
  SELECT CASE WHEN p ~ '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$' THEN
           (SELECT CASE WHEN v >= 2147483648 THEN (v - 4294967296)::integer ELSE v::integer END
              FROM (SELECT split_part(p, '.', 1)::bigint * 16777216 + split_part(p, '.', 2)::bigint * 65536
                         + split_part(p, '.', 3)::bigint * 256 + split_part(p, '.', 4)::bigint AS v) x)
         END;
$_$;


--
-- Name: opt2_smallint(text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.opt2_smallint(p text) RETURNS smallint
    LANGUAGE sql IMMUTABLE
    AS $_$
  SELECT CASE WHEN btrim(p) ~ '^-?[0-9]+$' THEN btrim(p)::smallint END;
$_$;


--
-- Name: opt2_snowflake_decode(bigint); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.opt2_snowflake_decode(p_id bigint) RETURNS TABLE(ts timestamp with time zone, worker_id integer, seq integer)
    LANGUAGE sql IMMUTABLE
    AS $$
  SELECT to_timestamp((((p_id >> 22) & 2199023255551) + 1704067200000) / 1000.0),
         ((p_id >> 12) & 1023)::integer,
         (p_id & 4095)::integer;
$$;


--
-- Name: opt2_snowflake_encode(bigint, integer, integer); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.opt2_snowflake_encode(p_ts_ms bigint, p_worker_id integer, p_seq integer) RETURNS bigint
    LANGUAGE sql IMMUTABLE
    AS $$
  SELECT (((p_ts_ms - 1704067200000) & 2199023255551) << 22)
       | ((p_worker_id & 1023) << 12)
       | (p_seq & 4095);
$$;


--
-- Name: opt2_trailpoints_json(bytea, text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.opt2_trailpoints_json(p_bin bytea, p_plate text DEFAULT NULL::text) RETURNS text
    LANGUAGE plpgsql STABLE
    AS $$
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
$$;


--
-- Name: opt2_v2_uvarint(bytea, integer); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.opt2_v2_uvarint(p_bin bytea, p_off integer, OUT val bigint, OUT next_off integer) RETURNS record
    LANGUAGE plpgsql IMMUTABLE STRICT
    AS $$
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
$$;


--
-- Name: rollback_trail_v3(); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.rollback_trail_v3() RETURNS void
    LANGUAGE plpgsql
    AS $_$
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
$_$;


--
-- Name: trail_cid_bytea(uuid); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.trail_cid_bytea(p_cid uuid) RETURNS bytea
    LANGUAGE sql IMMUTABLE STRICT
    AS $$ SELECT decode(replace(p_cid::text, '-', ''), 'hex') $$;


--
-- Name: trail_cid_hex(bytea); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.trail_cid_hex(p_cid bytea) RETURNS text
    LANGUAGE sql IMMUTABLE STRICT
    AS $$ SELECT encode(p_cid, 'hex') $$;


--
-- Name: trail_cid_hex(uuid); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.trail_cid_hex(p_cid uuid) RETURNS text
    LANGUAGE sql IMMUTABLE STRICT
    AS $$ SELECT replace(p_cid::text, '-', '') $$;


--
-- Name: trail_cid_uuid(bytea); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.trail_cid_uuid(p_cid bytea) RETURNS uuid
    LANGUAGE sql IMMUTABLE STRICT
    AS $$ SELECT encode(p_cid, 'hex')::uuid $$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: bronze_start_at; Type: TABLE; Schema: ctl; Owner: -
--

CREATE TABLE ctl.bronze_start_at (
    topic character varying(128) NOT NULL,
    partition_id integer NOT NULL,
    start_offset bigint NOT NULL,
    start_ingest_time timestamp with time zone NOT NULL,
    consumer_group character varying(128) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE bronze_start_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON TABLE ctl.bronze_start_at IS '湖仓 Bronze 权威起点时间戳登记（行内键值表）';


--
-- Name: COLUMN bronze_start_at.topic; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.bronze_start_at.topic IS 'Kafka 主题名';


--
-- Name: COLUMN bronze_start_at.partition_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.bronze_start_at.partition_id IS '分区标识';


--
-- Name: COLUMN bronze_start_at.start_offset; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.bronze_start_at.start_offset IS '起始 Kafka 位点';


--
-- Name: COLUMN bronze_start_at.start_ingest_time; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.bronze_start_at.start_ingest_time IS '起始摄取时间';


--
-- Name: COLUMN bronze_start_at.consumer_group; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.bronze_start_at.consumer_group IS 'Kafka 消费组名称';


--
-- Name: COLUMN bronze_start_at.created_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.bronze_start_at.created_at IS '创建时间';


--
-- Name: export_task; Type: TABLE; Schema: ctl; Owner: -
--

CREATE TABLE ctl.export_task (
    task_id character varying(32) NOT NULL,
    user_id character varying(64) NOT NULL,
    tenant_id character varying(64) NOT NULL,
    org_scope text NOT NULL,
    mode character varying(16) NOT NULL,
    export_type character varying(32) NOT NULL,
    time_from timestamp with time zone NOT NULL,
    time_to timestamp with time zone NOT NULL,
    fields_hash character varying(64) NOT NULL,
    status character varying(16) NOT NULL,
    object_key character varying(512),
    expires_at timestamp with time zone,
    approval_id character varying(64),
    approval_jti character varying(64),
    row_count bigint,
    purpose character varying(256),
    requested_by character varying(64) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    error text
);


--
-- Name: TABLE export_task; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON TABLE ctl.export_task IS '数据导出任务状态与控制表';


--
-- Name: COLUMN export_task.task_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.task_id IS '任务 ID';


--
-- Name: COLUMN export_task.user_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.user_id IS '用户 ID';


--
-- Name: COLUMN export_task.tenant_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.tenant_id IS '租户标识';


--
-- Name: COLUMN export_task.org_scope; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.org_scope IS '机构权限范围';


--
-- Name: COLUMN export_task.mode; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.mode IS '模式编码';


--
-- Name: COLUMN export_task.export_type; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.export_type IS '导出类型';


--
-- Name: COLUMN export_task.time_from; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.time_from IS '起始时间';


--
-- Name: COLUMN export_task.time_to; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.time_to IS '截止时间';


--
-- Name: COLUMN export_task.fields_hash; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.fields_hash IS '参与哈希的字段摘要';


--
-- Name: COLUMN export_task.status; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.status IS '状态';


--
-- Name: COLUMN export_task.object_key; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.object_key IS '对象存储对象键';


--
-- Name: COLUMN export_task.expires_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.expires_at IS '过期时间';


--
-- Name: COLUMN export_task.approval_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.approval_id IS 'ap省内al标识';


--
-- Name: COLUMN export_task.approval_jti; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.approval_jti IS '审批令牌 JWT ID';


--
-- Name: COLUMN export_task.row_count; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.row_count IS '行数';


--
-- Name: COLUMN export_task.purpose; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.purpose IS '用途说明';


--
-- Name: COLUMN export_task.requested_by; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.requested_by IS '请求发起人/服务';


--
-- Name: COLUMN export_task.created_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.created_at IS '创建时间';


--
-- Name: COLUMN export_task.error; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.export_task.error IS '错误信息';


--
-- Name: image_catalog; Type: TABLE; Schema: ctl; Owner: -
--

CREATE TABLE ctl.image_catalog (
    image_id character varying(32) NOT NULL,
    event_id character varying(128) NOT NULL,
    bucket character varying(64) NOT NULL,
    object_key character varying(512) NOT NULL,
    content_type character varying(32) DEFAULT 'image/jpeg'::character varying NOT NULL,
    size_bytes bigint NOT NULL,
    sha256 character(64) NOT NULL,
    width integer,
    height integer,
    capture_time timestamp with time zone NOT NULL,
    facility_type character varying(32) NOT NULL,
    facility_id character varying(64) NOT NULL,
    plate_token character varying(128),
    storage_class character varying(16) DEFAULT 'STANDARD'::character varying NOT NULL,
    retention_class character varying(16) DEFAULT 'R30'::character varying NOT NULL,
    legal_hold boolean DEFAULT false NOT NULL,
    ref_count integer DEFAULT 1 NOT NULL,
    status character varying(16) DEFAULT 'OK'::character varying NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT ck_ref_count CHECK ((ref_count >= 0))
);


--
-- Name: TABLE image_catalog; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON TABLE ctl.image_catalog IS '车辆抓拍图片目录索引表';


--
-- Name: COLUMN image_catalog.image_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.image_id IS '图片唯一标识';


--
-- Name: COLUMN image_catalog.event_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.event_id IS '事件唯一标识';


--
-- Name: COLUMN image_catalog.bucket; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.bucket IS '存储桶名称';


--
-- Name: COLUMN image_catalog.object_key; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.object_key IS '对象存储对象键';


--
-- Name: COLUMN image_catalog.content_type; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.content_type IS '内容类型';


--
-- Name: COLUMN image_catalog.size_bytes; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.size_bytes IS '字节大小';


--
-- Name: COLUMN image_catalog.sha256; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.sha256 IS 'SHA-256 摘要';


--
-- Name: COLUMN image_catalog.width; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.width IS '宽度';


--
-- Name: COLUMN image_catalog.height; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.height IS '高';


--
-- Name: COLUMN image_catalog.capture_time; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.capture_time IS '抓拍次';


--
-- Name: COLUMN image_catalog.facility_type; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.facility_type IS '设施类型';


--
-- Name: COLUMN image_catalog.facility_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.facility_id IS '门架/站点设施标识';


--
-- Name: COLUMN image_catalog.plate_token; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.plate_token IS '车牌 HMAC 令牌（去明文）';


--
-- Name: COLUMN image_catalog.storage_class; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.storage_class IS '存储类别';


--
-- Name: COLUMN image_catalog.retention_class; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.retention_class IS '数据保留级别';


--
-- Name: COLUMN image_catalog.legal_hold; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.legal_hold IS '司法保全标记（禁止删除）';


--
-- Name: COLUMN image_catalog.ref_count; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.ref_count IS '引用计数';


--
-- Name: COLUMN image_catalog.status; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.status IS '状态';


--
-- Name: COLUMN image_catalog.created_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.created_at IS '创建时间';


--
-- Name: COLUMN image_catalog.deleted_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_catalog.deleted_at IS '逻辑删除时间';


--
-- Name: image_deletion_audit; Type: TABLE; Schema: ctl; Owner: -
--

CREATE TABLE ctl.image_deletion_audit (
    audit_id character varying(32) NOT NULL,
    image_id character varying(32) NOT NULL,
    object_key character varying(512) NOT NULL,
    sha256 character(64) NOT NULL,
    reason character varying(64) NOT NULL,
    operator_id character varying(64) NOT NULL,
    approved_by character varying(64),
    deleted_at timestamp with time zone DEFAULT now() NOT NULL,
    detail jsonb
);


--
-- Name: TABLE image_deletion_audit; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON TABLE ctl.image_deletion_audit IS '抓拍图片删除审计表';


--
-- Name: COLUMN image_deletion_audit.audit_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_deletion_audit.audit_id IS '审计标识';


--
-- Name: COLUMN image_deletion_audit.image_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_deletion_audit.image_id IS '图片唯一标识';


--
-- Name: COLUMN image_deletion_audit.object_key; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_deletion_audit.object_key IS '对象存储对象键';


--
-- Name: COLUMN image_deletion_audit.sha256; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_deletion_audit.sha256 IS 'SHA-256 摘要';


--
-- Name: COLUMN image_deletion_audit.reason; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_deletion_audit.reason IS '原因';


--
-- Name: COLUMN image_deletion_audit.operator_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_deletion_audit.operator_id IS '操作人/处理机标识';


--
-- Name: COLUMN image_deletion_audit.approved_by; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_deletion_audit.approved_by IS 'ap省内ed人';


--
-- Name: COLUMN image_deletion_audit.deleted_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_deletion_audit.deleted_at IS '逻辑删除时间';


--
-- Name: COLUMN image_deletion_audit.detail; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.image_deletion_audit.detail IS '详情';


--
-- Name: ingest_audit; Type: TABLE; Schema: ctl; Owner: -
--

CREATE TABLE ctl.ingest_audit (
    audit_id character varying(26) NOT NULL,
    ingest_id character varying(26) NOT NULL,
    duplicate_of character varying(26) NOT NULL,
    dedupe_key character varying(512) NOT NULL,
    payload_hash character varying(64) NOT NULL,
    event_id character varying(128) NOT NULL,
    source_system character varying(64) NOT NULL,
    reason character varying(32) NOT NULL,
    detected_at timestamp with time zone DEFAULT now() NOT NULL,
    detail jsonb
);


--
-- Name: TABLE ingest_audit; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON TABLE ctl.ingest_audit IS '数据摄取批次审计表';


--
-- Name: COLUMN ingest_audit.audit_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.audit_id IS '审计标识';


--
-- Name: COLUMN ingest_audit.ingest_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.ingest_id IS '摄取批次唯一标识';


--
-- Name: COLUMN ingest_audit.duplicate_of; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.duplicate_of IS '重复记录指向的主记录标识';


--
-- Name: COLUMN ingest_audit.dedupe_key; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.dedupe_key IS '幂等去重键';


--
-- Name: COLUMN ingest_audit.payload_hash; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.payload_hash IS '载荷 JCS 规范化哈希';


--
-- Name: COLUMN ingest_audit.event_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.event_id IS '事件唯一标识';


--
-- Name: COLUMN ingest_audit.source_system; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.source_system IS '来源系统编码（如 HUAWEI_IOTDA）';


--
-- Name: COLUMN ingest_audit.reason; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.reason IS '原因';


--
-- Name: COLUMN ingest_audit.detected_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.detected_at IS '检测到异常的时间';


--
-- Name: COLUMN ingest_audit.detail; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.ingest_audit.detail IS '详情';


--
-- Name: leader_epoch; Type: TABLE; Schema: ctl; Owner: -
--

CREATE TABLE ctl.leader_epoch (
    lock_name character varying(64) NOT NULL,
    epoch bigint DEFAULT 0 NOT NULL,
    owner_id character varying(128) NOT NULL,
    lease_until timestamp with time zone NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE leader_epoch; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON TABLE ctl.leader_epoch IS 'Gold/写者选主 epoch 栅栏控制表';


--
-- Name: COLUMN leader_epoch.lock_name; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.leader_epoch.lock_name IS '分布式锁名称';


--
-- Name: COLUMN leader_epoch.epoch; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.leader_epoch.epoch IS '选主纪元号';


--
-- Name: COLUMN leader_epoch.owner_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.leader_epoch.owner_id IS '归属用户/机构标识';


--
-- Name: COLUMN leader_epoch.lease_until; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.leader_epoch.lease_until IS '租约到期时间';


--
-- Name: COLUMN leader_epoch.updated_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.leader_epoch.updated_at IS '最后更新时间';


--
-- Name: pre_bronze_gap; Type: TABLE; Schema: ctl; Owner: -
--

CREATE TABLE ctl.pre_bronze_gap (
    gap_id character varying(32) NOT NULL,
    topic character varying(128) NOT NULL,
    partition_id integer NOT NULL,
    gap_from_offset bigint NOT NULL,
    gap_to_offset bigint NOT NULL,
    reason character varying(64) NOT NULL,
    estimated_rows bigint,
    business_owner character varying(64),
    signed_status character varying(16) DEFAULT 'PENDING'::character varying NOT NULL,
    signed_at timestamp with time zone,
    evidence_ref character varying(512),
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ck_gap_range CHECK ((gap_to_offset >= gap_from_offset))
);


--
-- Name: TABLE pre_bronze_gap; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON TABLE ctl.pre_bronze_gap IS '入湖前位点缺口跟踪表';


--
-- Name: COLUMN pre_bronze_gap.gap_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.gap_id IS '位点缺口编号';


--
-- Name: COLUMN pre_bronze_gap.topic; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.topic IS 'Kafka 主题名';


--
-- Name: COLUMN pre_bronze_gap.partition_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.partition_id IS '分区标识';


--
-- Name: COLUMN pre_bronze_gap.gap_from_offset; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.gap_from_offset IS '缺口起始 Kafka 位点';


--
-- Name: COLUMN pre_bronze_gap.gap_to_offset; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.gap_to_offset IS '缺口结束 Kafka 位点';


--
-- Name: COLUMN pre_bronze_gap.reason; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.reason IS '原因';


--
-- Name: COLUMN pre_bronze_gap.estimated_rows; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.estimated_rows IS '预估行数';


--
-- Name: COLUMN pre_bronze_gap.business_owner; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.business_owner IS '业务归属方';


--
-- Name: COLUMN pre_bronze_gap.signed_status; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.signed_status IS '签署状态';


--
-- Name: COLUMN pre_bronze_gap.signed_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.signed_at IS '签署时间';


--
-- Name: COLUMN pre_bronze_gap.evidence_ref; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.evidence_ref IS '证据引用路径';


--
-- Name: COLUMN pre_bronze_gap.created_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.pre_bronze_gap.created_at IS '创建时间';


--
-- Name: trail_revision; Type: TABLE; Schema: ctl; Owner: -
--

CREATE TABLE ctl.trail_revision (
    revision_id character varying(32) NOT NULL,
    event_id character varying(128) NOT NULL,
    cid character varying(64),
    trajectory_id character varying(128),
    operation character varying(16) NOT NULL,
    source_version character varying(128),
    before_hash character varying(64),
    after_hash character varying(64),
    patch jsonb,
    operator_id character varying(64) NOT NULL,
    reason character varying(256),
    occurred_at timestamp with time zone NOT NULL,
    applied_online boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE trail_revision; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON TABLE ctl.trail_revision IS '轨迹修订审批与版本控制表';


--
-- Name: COLUMN trail_revision.revision_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.revision_id IS '修订版本 ID';


--
-- Name: COLUMN trail_revision.event_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.event_id IS '事件唯一标识';


--
-- Name: COLUMN trail_revision.cid; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN trail_revision.trajectory_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.trajectory_id IS '轨迹标识';


--
-- Name: COLUMN trail_revision.operation; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.operation IS '操作类型（INSERT/UPDATE/DELETE 等）';


--
-- Name: COLUMN trail_revision.source_version; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.source_version IS '源端版本号';


--
-- Name: COLUMN trail_revision.before_hash; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.before_hash IS '变更前内容哈希';


--
-- Name: COLUMN trail_revision.after_hash; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.after_hash IS '变更后内容哈希';


--
-- Name: COLUMN trail_revision.patch; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.patch IS '补丁内容（JSON/二进制）';


--
-- Name: COLUMN trail_revision.operator_id; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.operator_id IS '操作人/处理机标识';


--
-- Name: COLUMN trail_revision.reason; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.reason IS '原因';


--
-- Name: COLUMN trail_revision.occurred_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.occurred_at IS '事件发生时间';


--
-- Name: COLUMN trail_revision.applied_online; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.applied_online IS '是否已在线生效';


--
-- Name: COLUMN trail_revision.created_at; Type: COMMENT; Schema: ctl; Owner: -
--

COMMENT ON COLUMN ctl.trail_revision.created_at IS '创建时间';


--
-- Name: dim_plate_color; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dim_plate_color (
    dict_type character varying(64) NOT NULL,
    code integer NOT NULL,
    name character varying(64) NOT NULL,
    sort integer DEFAULT 0
);


--
-- Name: TABLE dim_plate_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dim_plate_color IS '车牌颜色码表（枚举字典）';


--
-- Name: COLUMN dim_plate_color.dict_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dim_plate_color.dict_type IS '字典类型';


--
-- Name: COLUMN dim_plate_color.code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dim_plate_color.code IS '编码';


--
-- Name: COLUMN dim_plate_color.name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dim_plate_color.name IS '名称';


--
-- Name: COLUMN dim_plate_color.sort; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dim_plate_color.sort IS '排序号';


--
-- Name: dwd_lczt_fwqjcxx; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dwd_lczt_fwqjcxx (
    agent_pk character varying(255) NOT NULL,
    yxtzj character varying(255),
    fwqbm character varying(255),
    fwqmc character varying(255),
    fxdm character varying(255),
    fxmc character varying(255),
    jd character varying(255),
    wd character varying(255),
    sslxbh character varying(255),
    sslxmc character varying(255),
    ssldbh character varying(255),
    ssldmc character varying(255),
    sczhkgs character varying(255),
    sczhszgs character varying(255),
    mj character varying(255),
    synx character varying(255),
    xzqhdm character varying(255),
    xzqhmc character varying(255),
    ssglzxbm character varying(255),
    ssglzxmc character varying(255),
    yyrq character varying(255),
    cws character varying(255),
    sfszlkk character varying(255),
    cdzs character varying(255),
    sfcyfw character varying(255),
    sftgzsfw character varying(255),
    sftgqxfw character varying(255),
    sftgcsfw character varying(255),
    sftgjyfw character varying(255),
    sftgcshfw character varying(255),
    lyxt character varying(255),
    load_time character varying(255),
    all_col_pk character varying(255)
);


--
-- Name: TABLE dwd_lczt_fwqjcxx; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dwd_lczt_fwqjcxx IS '服务区基础信息';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.agent_pk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.agent_pk IS '代理主键';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.yxtzj; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.yxtzj IS '源系统主键';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.fwqbm; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.fwqbm IS '服务区编码';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.fwqmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.fwqmc IS '服务区名称';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.fxdm; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.fxdm IS '方向代码';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.fxmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.fxmc IS '方向名称';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.jd; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.jd IS '经度';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.wd; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.wd IS '纬度';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sslxbh; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sslxbh IS '所属路线编号';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sslxmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sslxmc IS '所属路线名称';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.ssldbh; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.ssldbh IS '所属路段编号';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.ssldmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.ssldmc IS '所属路段名称';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sczhkgs; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sczhkgs IS '所处桩号(K格式)';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sczhszgs; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sczhszgs IS '所处桩号(数值格式)';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.mj; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.mj IS '面积(平方米)';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.synx; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.synx IS '使用年限';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.xzqhdm; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.xzqhdm IS '行政区划代码';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.xzqhmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.xzqhmc IS '行政区划名称';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.ssglzxbm; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.ssglzxbm IS '所属管理中心编码';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.ssglzxmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.ssglzxmc IS '所属管理中心名称';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.yyrq; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.yyrq IS '营业日期';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.cws; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.cws IS '车位数';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sfszlkk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sfszlkk IS '是否设置了卡口';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.cdzs; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.cdzs IS '充电桩数';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sfcyfw; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sfcyfw IS '是否餐饮服务';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sftgzsfw; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sftgzsfw IS '是否提供住宿服务';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sftgqxfw; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sftgqxfw IS '是否提供汽修服务';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sftgcsfw; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sftgcsfw IS '是否提供超市服务';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sftgjyfw; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sftgjyfw IS '是否提供加油服务';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.sftgcshfw; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.sftgcshfw IS '是否提供厕所服务';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.lyxt; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.lyxt IS '来源系统';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.load_time IS '加载日期';


--
-- Name: COLUMN dwd_lczt_fwqjcxx.all_col_pk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_fwqjcxx.all_col_pk IS '全字段MD5';


--
-- Name: dwd_lczt_sfsjcxx; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dwd_lczt_sfsjcxx (
    agent_pk character varying(255) NOT NULL,
    yxtzj character varying(255),
    sfsbm character varying(255),
    sfsmc character varying(255),
    jd character varying(255),
    wd character varying(255),
    sslxbh character varying(255),
    sslxmc character varying(255),
    ssldbh character varying(255),
    ssldmc character varying(255),
    sczh_k character varying(255),
    sczh_n character varying(255),
    ssglzxbm character varying(255),
    ssglzxmc character varying(255),
    lyxt character varying(255),
    load_time character varying(255),
    all_col_pk character varying(255)
);


--
-- Name: TABLE dwd_lczt_sfsjcxx; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dwd_lczt_sfsjcxx IS '收费所基础信息';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.agent_pk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.agent_pk IS '代理主键';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.yxtzj; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.yxtzj IS '源系统主键';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.sfsbm; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.sfsbm IS '收费所编码';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.sfsmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.sfsmc IS '收费所名称';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.jd; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.jd IS '经度';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.wd; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.wd IS '纬度';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.sslxbh; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.sslxbh IS '所属路线编号';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.sslxmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.sslxmc IS '所属路线名称';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.ssldbh; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.ssldbh IS '所属路段编号';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.ssldmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.ssldmc IS '所属路段名称';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.sczh_k; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.sczh_k IS '所处桩号(K格式)';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.sczh_n; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.sczh_n IS '所处桩号(数值格式)';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.ssglzxbm; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.ssglzxbm IS '所属管理中心编码';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.ssglzxmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.ssglzxmc IS '所属管理中心名称';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.lyxt; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.lyxt IS '来源系统';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.load_time IS '加载日期';


--
-- Name: COLUMN dwd_lczt_sfsjcxx.all_col_pk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfsjcxx.all_col_pk IS '全字段MD5';


--
-- Name: dwd_lczt_sfzjcxx; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dwd_lczt_sfzjcxx (
    agent_pk character varying(255) NOT NULL,
    yxtzj character varying(255),
    sfzdm character varying(255),
    sfzmc character varying(255),
    jd character varying(255),
    wd character varying(255),
    sslxbh character varying(255),
    sslxmc character varying(255),
    ssldbh character varying(255),
    ssldmc character varying(255),
    sczh_k character varying(255),
    sczh_n character varying(255),
    ssglzxbm character varying(255),
    ssglzxmc character varying(255),
    lyxt character varying(255),
    load_time character varying(255),
    all_col_pk character varying(255)
);


--
-- Name: TABLE dwd_lczt_sfzjcxx; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dwd_lczt_sfzjcxx IS '收费站基础信息';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.agent_pk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.agent_pk IS '代理主键';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.yxtzj; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.yxtzj IS '源系统主键';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.sfzdm; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.sfzdm IS '收费站代码';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.sfzmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.sfzmc IS '收费站名称';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.jd; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.jd IS '经度';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.wd; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.wd IS '纬度';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.sslxbh; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.sslxbh IS '所属路线编号';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.sslxmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.sslxmc IS '所属路线名称';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.ssldbh; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.ssldbh IS '所属路段编号';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.ssldmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.ssldmc IS '所属路段名称';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.sczh_k; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.sczh_k IS '所处桩号(K格式)';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.sczh_n; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.sczh_n IS '所处桩号(数值格式)';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.ssglzxbm; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.ssglzxbm IS '所属管理中心编码';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.ssglzxmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.ssglzxmc IS '所属管理中心名称';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.lyxt; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.lyxt IS '来源系统';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.load_time IS '加载日期';


--
-- Name: COLUMN dwd_lczt_sfzjcxx.all_col_pk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.dwd_lczt_sfzjcxx.all_col_pk IS '全字段MD5';


--
-- Name: ods_cxzt_fwqclls; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_cxzt_fwqclls (
    big_id bigint CONSTRAINT ods_cxzt_fwqclls_opt2_big_id_not_null NOT NULL,
    crosstime timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    vehicle_brand smallint,
    roll_vehicle_type smallint,
    direction smallint,
    plate_type smallint,
    danger_mark smallint,
    axle_count smallint,
    device_id smallint,
    ip_address integer,
    service_id smallint,
    vehicle_type smallint,
    grade_level smallint,
    plate character varying(16),
    datauuid uuid
);


--
-- Name: TABLE ods_cxzt_fwqclls; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_cxzt_fwqclls IS '服务区车辆抓拍历史流水表（ODS）';


--
-- Name: COLUMN ods_cxzt_fwqclls.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_cxzt_fwqclls.crosstime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.crosstime IS 'cross次';


--
-- Name: COLUMN ods_cxzt_fwqclls.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.load_time IS '数据加载时间';


--
-- Name: COLUMN ods_cxzt_fwqclls.vehicle_brand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.vehicle_brand IS '车辆品牌';


--
-- Name: COLUMN ods_cxzt_fwqclls.roll_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.roll_vehicle_type IS '计费/滚存车辆类型';


--
-- Name: COLUMN ods_cxzt_fwqclls.direction; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.direction IS '方向编码（0=上行/1=下行或按字典约定）';


--
-- Name: COLUMN ods_cxzt_fwqclls.plate_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.plate_type IS '车牌类型';


--
-- Name: COLUMN ods_cxzt_fwqclls.danger_mark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.danger_mark IS '危险品标志';


--
-- Name: COLUMN ods_cxzt_fwqclls.axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.axle_count IS '轴数';


--
-- Name: COLUMN ods_cxzt_fwqclls.device_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.device_id IS '设备 ID';


--
-- Name: COLUMN ods_cxzt_fwqclls.ip_address; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.ip_address IS 'IP 地址';


--
-- Name: COLUMN ods_cxzt_fwqclls.service_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.service_id IS '服务区/服务标识';


--
-- Name: COLUMN ods_cxzt_fwqclls.vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.vehicle_type IS '车型编码';


--
-- Name: COLUMN ods_cxzt_fwqclls.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.grade_level IS '等级编码';


--
-- Name: COLUMN ods_cxzt_fwqclls.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN ods_cxzt_fwqclls.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls.datauuid IS '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）';


--
-- Name: ods_cxzt_fwqclls_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_cxzt_fwqclls_legacy (
    big_id bigint CONSTRAINT ods_cxzt_fwqclls_big_id_not_null NOT NULL,
    datauuid character varying(50),
    targetpicurl character varying(1024),
    vehiclebrand character varying(128),
    platepicurl character varying(1024),
    rollvehiclestype character varying(64),
    plateno character varying(64),
    directionname character varying(64),
    platetype character varying(64),
    dangmark character varying(16),
    crosstime timestamp without time zone,
    axles character varying(128),
    devicename character varying(128),
    ipaddress character varying(64),
    servicename character varying(128),
    vehicletype character varying(64),
    load_time character varying(32),
    grade_level character varying(64)
);


--
-- Name: TABLE ods_cxzt_fwqclls_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_cxzt_fwqclls_legacy IS '服务区车辆流水';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.datauuid IS '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.targetpicurl; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.targetpicurl IS '抓拍照片url';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.vehiclebrand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.vehiclebrand IS '车辆品牌';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.platepicurl; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.platepicurl IS '车牌照片';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.rollvehiclestype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.rollvehiclestype IS '车类型';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.plateno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.plateno IS '车牌';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.directionname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.directionname IS '方向名称';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.platetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.platetype IS '车牌类型';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.dangmark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.dangmark IS '是否危化品车';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.crosstime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.crosstime IS '通过时间（分区字段）';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.axles; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.axles IS '坐标';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.devicename; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.devicename IS '设备名称';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.ipaddress; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.ipaddress IS 'IP地址';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.servicename; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.servicename IS '服务区名称';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.vehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.vehicletype IS '车辆类型';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.load_time IS '加载时间';


--
-- Name: COLUMN ods_cxzt_fwqclls_legacy.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_cxzt_fwqclls_legacy.grade_level IS '分类分级';


--
-- Name: ods_cxzt_fwqclls_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_cxzt_fwqclls_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_cxzt_fwqclls_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_cxzt_fwqclls_big_id_seq OWNED BY jl_data01.ods_cxzt_fwqclls_legacy.big_id;


--
-- Name: ods_fk_remap_audit; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_fk_remap_audit (
    flow_table text NOT NULL,
    row_id text NOT NULL,
    fk_column text NOT NULL,
    old_id bigint,
    dim_code text,
    reason text NOT NULL,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: TABLE ods_fk_remap_audit; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_fk_remap_audit IS '去 dim 外键重映射审计日志表';


--
-- Name: COLUMN ods_fk_remap_audit.flow_table; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_fk_remap_audit.flow_table IS '来源流水表名';


--
-- Name: COLUMN ods_fk_remap_audit.row_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_fk_remap_audit.row_id IS '行唯一标识';


--
-- Name: COLUMN ods_fk_remap_audit.fk_column; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_fk_remap_audit.fk_column IS 'fk字段';


--
-- Name: COLUMN ods_fk_remap_audit.old_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_fk_remap_audit.old_id IS '迁移前旧主键';


--
-- Name: COLUMN ods_fk_remap_audit.dim_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_fk_remap_audit.dim_code IS '字典维度编码';


--
-- Name: COLUMN ods_fk_remap_audit.reason; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_fk_remap_audit.reason IS '原因';


--
-- Name: COLUMN ods_fk_remap_audit.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_fk_remap_audit.created_at IS '创建时间';


--
-- Name: ods_lwsf_etc_split_result_gantry; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwsf_etc_split_result_gantry (
    big_id bigint NOT NULL,
    tollprovinceid character varying(64),
    issuerid character varying(64),
    id character varying(128),
    passid character varying(64),
    exitfeetype integer,
    extransactionid character varying(128),
    extime timestamp(6) without time zone,
    extollstationname character varying(255),
    extolllaneid character varying(64),
    vlp character varying(32),
    vlpc integer,
    mediatype integer,
    entolllaneid character varying(64),
    exfee bigint,
    splitfee bigint,
    prosplittype integer,
    splitownercount integer,
    splitownergroup character varying(8000),
    splitownerfeegroup character varying(8000),
    load_time timestamp(6) without time zone,
    grade_level character varying(64)
);


--
-- Name: TABLE ods_lwsf_etc_split_result_gantry; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwsf_etc_split_result_gantry IS '清分结算-ETC 交易';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.big_id IS '主键ID';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.tollprovinceid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.tollprovinceid IS '收费方省中心';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.issuerid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.issuerid IS '发行服务机构Id';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.id IS '省中心组合通行流水id（passId + "_" + enPointId + "_" + entime）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.passid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.passid IS '通行标识ID（车辆通行唯一编号）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.exitfeetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.exitfeetype IS '计费方式（1-按OBU内累计优惠后金额计费；3-按CPC卡内累计金额计费；4-省中心在线服务计费）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.extransactionid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.extransactionid IS '出口交易编号（车道编号 + 交易批次号YYYYMMDDHH + 批次内流水号6位）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.extime IS '出口交易时间';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.extollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.extollstationname IS '出口收费站名称';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.extolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.extolllaneid IS '出口车道编号';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.vlp; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.vlp IS '实际车牌号';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.vlpc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.vlpc IS '实际车牌颜色';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.mediatype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.mediatype IS '通行介质（1-OBU；2-CPC卡；3-纸券；9-无通行介质）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.entolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.entolllaneid IS '入口车道编号';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.exfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.exfee IS '总交易金额（单位：分）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.splitfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.splitfee IS '拆分本集团总金额（单位：分）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.prosplittype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.prosplittype IS '拆分原则（1-精确拆分；2-通行记录比例拆分）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.splitownercount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.splitownercount IS '拆分数量';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.splitownergroup; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.splitownergroup IS '拆分编码组合（用/分割）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.splitownerfeegroup; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.splitownerfeegroup IS '拆分实收金额组合（用/分割）';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.load_time IS '加载时间';


--
-- Name: COLUMN ods_lwsf_etc_split_result_gantry.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_etc_split_result_gantry.grade_level IS '分类分级';


--
-- Name: ods_lwsf_etc_split_result_gantry_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_lwsf_etc_split_result_gantry_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_lwsf_etc_split_result_gantry_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_lwsf_etc_split_result_gantry_big_id_seq OWNED BY jl_data01.ods_lwsf_etc_split_result_gantry.big_id;


--
-- Name: ods_lwsf_ex_cross_cpc_waste; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwsf_ex_cross_cpc_waste (
    big_id bigint NOT NULL,
    tollprovinceid character varying(64),
    id character varying(128),
    passid character varying(64),
    exitfeetype integer,
    extransactionid character varying(128),
    extime timestamp(6) without time zone,
    extollstationname character varying(255),
    extolllaneid character varying(64),
    vlp character varying(32),
    vlpc integer,
    mediatype integer,
    entolllaneid character varying(64),
    exfee bigint,
    splitfee bigint,
    prosplittype integer,
    splitownercount integer,
    splitownergroup character varying(8000),
    splitownerfeegroup character varying(8000),
    load_time timestamp(6) without time zone,
    grade_level character varying(64)
);


--
-- Name: TABLE ods_lwsf_ex_cross_cpc_waste; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwsf_ex_cross_cpc_waste IS '清分结算-其他交易流水';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.big_id IS '主键ID';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.tollprovinceid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.tollprovinceid IS '收费方省中心';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.id IS '省中心组合通行流水id（passId+"_"+enPointId+"_"+entime）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.passid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.passid IS '通行标识ID（车辆通行唯一编号）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.exitfeetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.exitfeetype IS '计费方式（1-OBU累计优惠后金额；3-CPC卡累计金额；4-省中心在线服务）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.extransactionid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.extransactionid IS '出口交易编号（出口车道编号+交易批次号YYYYMMDDHH+批次内流水号6位）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.extime IS '出口交易时间（YYYY-MM-DDTHH:mm:ss）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.extollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.extollstationname IS '出口收费站名称';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.extolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.extolllaneid IS '出口车道编号';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.vlp; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.vlp IS '实际车牌号';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.vlpc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.vlpc IS '实际车牌颜色';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.mediatype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.mediatype IS '通行介质（1-OBU；2-CPC卡；3-纸券；9-无通行介质）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.entolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.entolllaneid IS '入口车道编号';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.exfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.exfee IS '总交易金额（单位：分）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.splitfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.splitfee IS '拆分本集团总金额（单位：分）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.prosplittype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.prosplittype IS '拆分原则（1-精确拆分；2-通行记录比例拆分）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.splitownercount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.splitownercount IS '拆分数量';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.splitownergroup; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.splitownergroup IS '拆分编码组合（用/分割）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.splitownerfeegroup; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.splitownerfeegroup IS '拆分实收金额组合（用/分割）';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.load_time IS '加载时间';


--
-- Name: COLUMN ods_lwsf_ex_cross_cpc_waste.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_ex_cross_cpc_waste.grade_level IS '分类分级';


--
-- Name: ods_lwsf_ex_cross_cpc_waste_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_lwsf_ex_cross_cpc_waste_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_lwsf_ex_cross_cpc_waste_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_lwsf_ex_cross_cpc_waste_big_id_seq OWNED BY jl_data01.ods_lwsf_ex_cross_cpc_waste.big_id;


--
-- Name: ods_lwsf_roadtoll_change_waste; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwsf_roadtoll_change_waste (
    big_id bigint NOT NULL,
    id character varying(128),
    tollprovinceid character varying(64),
    issuerid character varying(64),
    transactionid character varying(128),
    passid character varying(64),
    extime timestamp(6) without time zone,
    vlpc integer,
    vlp character varying(32),
    originalfee numeric(18,2),
    fee numeric(18,2),
    extollstationname character varying(255),
    extolllaneid character varying(64),
    ldate timestamp(0) without time zone,
    splitownercount integer,
    splitownergroup character varying(8000),
    splitownerfeegroup character varying(8000),
    load_time timestamp(6) without time zone,
    grade_level character varying(64)
);


--
-- Name: TABLE ods_lwsf_roadtoll_change_waste; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwsf_roadtoll_change_waste IS '清分结算-通行费变更流水';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.big_id IS '主键ID';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.id IS '调整流水编号（原始收费交易编号37位 + 交易类型1位 + 流水号1位）';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.tollprovinceid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.tollprovinceid IS '收费方省中心编号';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.issuerid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.issuerid IS '发行服务机构编号';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.transactionid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.transactionid IS '原始交易编号';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.passid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.passid IS '通行ID';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.extime IS '出口时间';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.vlpc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.vlpc IS '车牌颜色';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.vlp; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.vlp IS '车牌号';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.originalfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.originalfee IS '原交易金额';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.fee IS '变更金额';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.extollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.extollstationname IS '出口收费站名称';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.extolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.extolllaneid IS '出口车道号（国标）';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.ldate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.ldate IS '逻辑日期（跨省交易填生成日期）';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.splitownercount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.splitownercount IS '拆分数量';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.splitownergroup; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.splitownergroup IS '拆分编码组合（用/分割）';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.splitownerfeegroup; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.splitownerfeegroup IS '拆分实收金额组合（用/分割）';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.load_time IS '加载时间';


--
-- Name: COLUMN ods_lwsf_roadtoll_change_waste.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwsf_roadtoll_change_waste.grade_level IS '分类分级';


--
-- Name: ods_lwsf_roadtoll_change_waste_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_lwsf_roadtoll_change_waste_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_lwsf_roadtoll_change_waste_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_lwsf_roadtoll_change_waste_big_id_seq OWNED BY jl_data01.ods_lwsf_roadtoll_change_waste.big_id;


--
-- Name: ods_lwzxsfsj_fee_gantry_fusion_01; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01 (
    big_id character varying(255) NOT NULL,
    actualfeeclass character varying(50),
    axlecount integer,
    createtime timestamp(6) without time zone,
    discountfee integer,
    electricalpercentage integer,
    enaxlecount integer,
    entime timestamp(6) without time zone,
    entolllanehex character varying(100),
    entolllaneid character varying(100),
    entollstationid character varying(100),
    entollstationname character varying(500),
    envehicleclass integer,
    envehicleid character varying(100),
    envehicleidcolor character varying(50),
    envehicletype integer,
    enweight integer,
    entryoperatorid character varying(100),
    extime timestamp(6) without time zone,
    extolllaneid character varying(100),
    extollstationid character varying(100),
    extollstationname character varying(100),
    exvehicleclass integer,
    exvehicleid character varying(100),
    exvehicletype integer,
    exweight integer,
    exitid character varying(1000),
    fee integer,
    feeboardplay character varying(50),
    feemileage integer,
    feerate character varying(50),
    fusiondesc character varying(1000),
    fusionflag character varying(1000),
    id character varying(1000),
    identification character varying(1000),
    identifyvehicleid character varying(1000),
    identifyvehicleidcolor character varying(1000),
    lanetype character varying(1000),
    mediano character varying(1000),
    mediatype character varying(1000),
    nocardcount integer,
    obuid character varying(1000),
    obusign character varying(1000),
    obutotalamount integer,
    obutotaldiscountamount integer,
    operid character varying(1000),
    params character varying(1000),
    passid character varying(1000),
    paycardid character varying(1000),
    payfee integer,
    paytype character varying(100),
    provfee integer,
    provtranscount integer,
    provincecount integer,
    receivetime timestamp(6) without time zone,
    shift character varying(1000),
    shortfee integer,
    shortfeemileage integer,
    signstatus character varying(1000),
    spcrateversion character varying(1000),
    specialtype character varying(1000),
    splitprovince character varying(10000),
    tac character varying(1000),
    terminalno character varying(1000),
    terminaltransno character varying(1000),
    transfee integer,
    transpaytype character varying(1000),
    transtype character varying(1000),
    vehiclesign character varying(1000),
    vehiclesignid character varying(1000),
    vid character varying(1000),
    load_time timestamp(6) without time zone,
    grade_level integer
);


--
-- Name: TABLE ods_lwzxsfsj_fee_gantry_fusion_01; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01 IS '交易流水';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.actualfeeclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.actualfeeclass IS '实际计费方式';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.axlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.axlecount IS '车轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.createtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.createtime IS '创建时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.discountfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.discountfee IS '优惠金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.electricalpercentage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.electricalpercentage IS '单片式OBU/CPC卡电量百分比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.enaxlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.enaxlecount IS '入口车轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.entime IS '入站时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.entolllanehex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.entolllanehex IS '入口车道hex';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.entolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.entolllaneid IS '入口车道ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.entollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.entollstationid IS '入口收费站编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.entollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.entollstationname IS '入口收费站名称';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.envehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.envehicleclass IS '入口车种';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.envehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.envehicleid IS '入口车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.envehicleidcolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.envehicleidcolor IS '入口车牌号+颜色';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.envehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.envehicletype IS '入口车型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.enweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.enweight IS '入口称重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.entryoperatorid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.entryoperatorid IS '入口操作人员id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.extime IS '出站时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.extolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.extolllaneid IS '出口车道号编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.extollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.extollstationid IS '出口收费站编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.extollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.extollstationname IS '出口收费站名称';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.exvehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.exvehicleclass IS '出口车种';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.exvehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.exvehicleid IS '出口车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.exvehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.exvehicletype IS '出口车型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.exweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.exweight IS '出口称重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.exitid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.exitid IS '出口id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.fee IS '费用';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.feeboardplay; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.feeboardplay IS '费显显示信息';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.feemileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.feemileage IS '收费里程';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.feerate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.feerate IS '交易金额占比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.fusiondesc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.fusiondesc IS '融合描述';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.fusionflag; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.fusionflag IS '融合标识,';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.id IS 'ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.identification; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.identification IS '开票标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.identifyvehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.identifyvehicleid IS '出口识别车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.identifyvehicleidcolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.identifyvehicleidcolor IS '出口识别车牌号+颜色';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.lanetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.lanetype IS '出口车道类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.mediano; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.mediano IS '介质编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.mediatype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.mediatype IS '通行介质';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.nocardcount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.nocardcount IS '标签无卡累计次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.obuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.obuid IS 'OBU序号编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.obusign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.obusign IS 'OBU 单/双片标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.obutotalamount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.obutotalamount IS '0BU 总累计交易金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.obutotaldiscountamount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.obutotaldiscountamount IS 'OBU累计优惠后通行费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.operid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.operid IS '操作id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.params; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.params IS '参数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.passid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.passid IS '通行id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.paycardid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.paycardid IS '支付id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.payfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.payfee IS '应收总额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.paytype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.paytype IS '支付类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.provfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.provfee IS '省内通行费(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.provtranscount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.provtranscount IS '本省交易成功次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.provincecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.provincecount IS '通行省份个数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.receivetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.receivetime IS '接收时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.shift; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.shift IS '工班号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.shortfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.shortfee IS '最短收费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.shortfeemileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.shortfeemileage IS '最短路径里程数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.signstatus; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.signstatus IS '标记状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.spcrateversion; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.spcrateversion IS '全网最小费额费率版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.specialtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.specialtype IS '特殊类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.splitprovince; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.splitprovince IS '多条省内交易信息';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.tac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.tac IS 'TAC码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.terminalno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.terminalno IS '终端机编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.terminaltransno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.terminaltransno IS 'PSAM卡脱机交易序列号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.transfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.transfee IS '卡面扣费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.transpaytype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.transpaytype IS '交易支付类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.transtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.transtype IS '交易类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.vehiclesign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.vehiclesign IS '车辆识别标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.vehiclesignid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.vehiclesignid IS '车牌识别流水号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.vid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.vid IS '车牌号ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.load_time IS '加载时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_gantry_fusion_01.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01.grade_level IS '分类分级';


--
-- Name: ods_lwzxsfsj_fee_records_01; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_records_01 (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_records_01_opt2_big_id_not_null NOT NULL,
    transtime timestamp(6) without time zone,
    entime timestamp(6) without time zone,
    receivetime timestamp(6) without time zone,
    lastgantrytime timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    gantry_id smallint,
    gantry_type smallint,
    gantry_order_num integer,
    entry_station_id smallint,
    entry_lane_id smallint,
    plate_color smallint,
    media_type smallint,
    trade_type smallint,
    trans_type smallint,
    service_type smallint,
    axle_count smallint,
    total_weight integer,
    obu_id integer,
    fee integer,
    pay_fee integer,
    discount_fee integer,
    fee_mileage integer,
    path_fit_flag smallint,
    match_status smallint,
    deal_status smallint,
    pass_state smallint,
    obu_pass_state smallint,
    trade_result smallint,
    obu_trade_result smallint,
    rate_fit_count smallint,
    rate_version smallint,
    grade_level smallint,
    plate character varying(16),
    vehicle_class smallint,
    vehicle_type smallint,
    trans_fee integer,
    terminal_no bigint,
    terminal_trans_no bigint,
    entry_lane_type smallint,
    cid_legacy character varying(36),
    obu_sn bytea,
    obu_mac bytea,
    cid uuid
);


--
-- Name: TABLE ods_lwzxsfsj_fee_records_01; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_records_01 IS '门架交易流水（收费记录）主表（ODS）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.transtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.transtime IS '交易时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.entime IS '入口时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.receivetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.receivetime IS '接收时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.lastgantrytime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.lastgantrytime IS '上一门架通行时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.load_time IS '数据加载时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.gantry_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.gantry_id IS '门架标识/编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.gantry_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.gantry_type IS '门架类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.gantry_order_num; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.gantry_order_num IS '门架顺序号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.entry_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.entry_station_id IS '入口站标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.entry_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.entry_lane_id IS '入口车道号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.plate_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.plate_color IS '车牌颜色';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.media_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.media_type IS '媒介类型（1=OBU 等，见 opt2_code_map）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.trade_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.trade_type IS '交易类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.trans_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.trans_type IS '交易类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.service_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.service_type IS '服务区/服务类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.axle_count IS '轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.total_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.total_weight IS '车货总重(kg)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.obu_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.obu_id IS 'OBU标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.fee IS '交易费额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.pay_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.pay_fee IS '实付金额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.discount_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.discount_fee IS '优惠金额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.fee_mileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.fee_mileage IS '计费里程(km)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.path_fit_flag; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.path_fit_flag IS '路径拟合标志';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.match_status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.match_status IS '匹配状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.deal_status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.deal_status IS '处理状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.pass_state; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.pass_state IS '通行状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.obu_pass_state; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.obu_pass_state IS 'OBU 通行状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.trade_result; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.trade_result IS '交易结果码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.obu_trade_result; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.obu_trade_result IS 'OBU 交易结果码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.rate_fit_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.rate_fit_count IS '费率拟合次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.rate_version; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.rate_version IS '费率版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.grade_level IS '等级编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.vehicle_class IS '车辆收费类别';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.vehicle_type IS '车型编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.trans_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.trans_fee IS '交易应收金额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.terminal_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.terminal_no IS '终端机编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.terminal_trans_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.terminal_trans_no IS '终端交易流水号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.entry_lane_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.entry_lane_type IS '入口车道类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.cid_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.cid_legacy IS 'legacy 旧版轨迹标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.obu_sn; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.obu_sn IS 'OBU 序列号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.obu_mac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.obu_mac IS 'OBU MAC 地址';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: ods_lwzxsfsj_fee_records_01_ext; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_records_01_ext (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_records_01_ext_opt2_big_id_not_null NOT NULL,
    algorithm_identifier smallint,
    antenna_id smallint,
    balance_after bigint,
    balance_before bigint,
    card_fee_sum_after bigint,
    card_fee_sum_before bigint,
    computer_order smallint,
    consume_time integer,
    cpu_card_id character varying(16),
    cpu_card_type smallint,
    cpu_end_date character varying(12),
    cpu_issue_id character varying(16),
    cpu_net_id character varying(4),
    cpu_start_date character varying(12),
    cpu_version character varying(2),
    discount_fee_group character varying(128),
    fee_calc_result smallint,
    fee_calc_special smallint,
    fee_calc_specials smallint,
    fee_group character varying(160),
    fee_info1 character varying(384),
    fee_info2 character varying(192),
    fee_info3 character varying(160),
    fee_prov_begin_hex character varying(8),
    fee_spare1 character varying(8),
    fee_spare2 character varying(8),
    gantry_hex_opposite character varying(16),
    key_version character varying(2),
    last_gantry_hex character varying(8),
    nocard_times_after smallint,
    nocard_times_before smallint,
    obu_electrical smallint,
    obu_end_date character varying(8),
    obu_fee_sum_after integer,
    obu_fee_sum_before integer,
    obu_info_type_read smallint,
    obu_info_type_write smallint,
    obu_issue_id character varying(16),
    obu_last_gantry_hex character varying(8),
    obu_mileage_after integer,
    obu_mileage_before integer,
    obu_pay_fee_sum_after integer,
    obu_pay_fee_sum_before integer,
    obu_prov_fee_sum_after integer,
    obu_prov_fee_sum_before integer,
    obu_prov_pay_fee_sum_after integer,
    obu_prov_pay_fee_sum_before integer,
    obu_prov_trade_succ_num_after integer,
    obu_prov_trade_succ_num_before integer,
    obu_sign smallint,
    obu_start_date character varying(8),
    obu_state character varying(4),
    obu_total_trade_succ_num_after integer,
    obu_total_trade_succ_num_before integer,
    obu_version character varying(2),
    pay_fee_group character varying(160),
    prov_min_fee integer,
    province_num_after smallint,
    province_num_before smallint,
    rate_compute smallint,
    read_ciphertext_verify smallint,
    tac character varying(8),
    toll_interval_id text,
    toll_interval_sign character varying(64),
    trade_read_ciphertext character varying(16),
    trade_write_ciphertext character varying(16),
    trans_no character varying(8),
    vehicle_height integer,
    vehicle_length integer,
    vehicle_seat character varying(8),
    vehicle_sign character varying(4),
    vehicle_user_type smallint,
    vehicle_width integer,
    verify_code character varying(24)
);


--
-- Name: TABLE ods_lwzxsfsj_fee_records_01_ext; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_records_01_ext IS '门架交易流水扩展表（与主表按 big_id 关联）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.algorithm_identifier; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.algorithm_identifier IS '加密/签名算法标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.antenna_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.antenna_id IS '路侧天线(RSU)编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.balance_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.balance_after IS '操作后卡内余额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.balance_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.balance_before IS '操作前卡内余额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.card_fee_sum_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.card_fee_sum_after IS '交易后 CPU 卡累计消费总额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.card_fee_sum_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.card_fee_sum_before IS '交易前 CPU 卡累计消费总额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.computer_order; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.computer_order IS '计算机系统编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.consume_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.consume_time IS '消费/消耗时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.cpu_card_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.cpu_card_id IS 'CPU 卡号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.cpu_card_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.cpu_card_type IS 'CPU 卡类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.cpu_end_date; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.cpu_end_date IS 'CPU 卡有效期止';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.cpu_issue_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.cpu_issue_id IS 'CPU 卡发行方标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.cpu_net_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.cpu_net_id IS 'CPU 卡网络标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.cpu_start_date; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.cpu_start_date IS 'CPU 卡有效期起';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.cpu_version; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.cpu_version IS 'CPU 卡版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.discount_fee_group; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.discount_fee_group IS '优惠费用分组';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_calc_result; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_calc_result IS '费率计算结果';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_calc_special; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_calc_special IS '特殊计费计算结果';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_calc_specials; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_calc_specials IS '特殊计费明细集合';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_group; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_group IS '费用分组';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_info1; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_info1 IS '费用扩展信息1';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_info2; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_info2 IS '费用扩展信息2';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_info3; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_info3 IS '费用扩展信息3';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_prov_begin_hex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_prov_begin_hex IS '本省计费起始门架 hex';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_spare1; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_spare1 IS '费用备用字段1';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.fee_spare2; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.fee_spare2 IS '费用备用字段2';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.gantry_hex_opposite; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.gantry_hex_opposite IS '对向门架 hex 编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.key_version; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.key_version IS '密钥版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.last_gantry_hex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.last_gantry_hex IS '上一门架 hex 编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.nocard_times_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.nocard_times_after IS '操作后无卡次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.nocard_times_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.nocard_times_before IS '操作前无卡次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_electrical; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_electrical IS 'OBU 电量状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_end_date; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_end_date IS 'OBU 有效期止';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_fee_sum_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_fee_sum_after IS '交易后 OBU 累计消费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_fee_sum_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_fee_sum_before IS '交易前 OBU 累计消费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_info_type_read; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_info_type_read IS 'OBU 读取信息类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_info_type_write; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_info_type_write IS 'OBU 写入信息类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_issue_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_issue_id IS 'OBU 发行方标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_last_gantry_hex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_last_gantry_hex IS 'OBU 内上一门架 hex';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_mileage_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_mileage_after IS '交易后 OBU 累计里程';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_mileage_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_mileage_before IS '交易前 OBU 累计里程';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_pay_fee_sum_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_pay_fee_sum_after IS '交易后 OBU 累计实付金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_pay_fee_sum_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_pay_fee_sum_before IS '交易前 OBU 累计实付金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_prov_fee_sum_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_prov_fee_sum_after IS '交易后省内 OBU 累计应收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_prov_fee_sum_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_prov_fee_sum_before IS '交易前省内 OBU 累计应收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_prov_pay_fee_sum_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_prov_pay_fee_sum_after IS '交易后省内 OBU 累计实收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_prov_pay_fee_sum_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_prov_pay_fee_sum_before IS '交易前省内 OBU 累计实收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_prov_trade_succ_num_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_prov_trade_succ_num_after IS '交易后省内 OBU 累计交易成功次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_prov_trade_succ_num_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_prov_trade_succ_num_before IS '交易前省内 OBU 累计交易成功次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_sign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_sign IS 'OBU 签名数据';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_start_date; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_start_date IS 'OBU 有效期起';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_state; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_state IS 'OBU 状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_total_trade_succ_num_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_total_trade_succ_num_after IS '交易后 OBU 总成功次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_total_trade_succ_num_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_total_trade_succ_num_before IS '交易前 OBU 总成功次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.obu_version; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.obu_version IS 'OBU 版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.pay_fee_group; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.pay_fee_group IS '支付费用分组';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.prov_min_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.prov_min_fee IS '省内最低费额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.province_num_after; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.province_num_after IS '操作后省份计数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.province_num_before; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.province_num_before IS '操作前省份计数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.rate_compute; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.rate_compute IS '费率计算标记';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.read_ciphertext_verify; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.read_ciphertext_verify IS '读回密文校验结果';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.tac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.tac IS '交易验证码(TAC)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.toll_interval_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.toll_interval_id IS '收费区间编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.toll_interval_sign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.toll_interval_sign IS '收费区间签名';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.trade_read_ciphertext; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.trade_read_ciphertext IS '交易读卡密文';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.trade_write_ciphertext; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.trade_write_ciphertext IS '交易写卡密文';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.trans_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.trans_no IS '交易流水号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.vehicle_height; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.vehicle_height IS '车高(mm)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.vehicle_length; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.vehicle_length IS '车长(mm)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.vehicle_seat; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.vehicle_seat IS '座位数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.vehicle_sign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.vehicle_sign IS '车辆特征签名';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.vehicle_user_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.vehicle_user_type IS '车辆用户类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.vehicle_width; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.vehicle_width IS '车宽(mm)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_ext.verify_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_ext.verify_code IS '校验验证码';


--
-- Name: ods_lwzxsfsj_fee_records_01_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_records_01_legacy (
    big_id character varying(50) CONSTRAINT ods_lwzxsfsj_fee_records_01_big_id_not_null NOT NULL,
    algorithmidentifier character varying(100),
    antennaid character varying(100),
    axlecount integer,
    balanceafter numeric(18,2),
    balancebefore numeric(18,2),
    cardfeesumafter numeric(18,2),
    cardfeesumbefore numeric(18,2),
    computerorder character varying(100),
    consumetime integer,
    cpucardid character varying(100),
    cpucardtype character varying(100),
    cpuenddate character varying(20),
    cpuissueid character varying(100),
    cpunetid character varying(100),
    cpustartdate character varying(20),
    cpuvehicleplate character varying(100),
    cpuvehicletype character varying(100),
    cpuversion character varying(100),
    dealstatus character varying(100),
    discountfee numeric(18,2),
    discountfeegroup character varying(1000),
    enlanetype character varying(100),
    entime timestamp(6) without time zone,
    entolllaneid character varying(100),
    entollstationhex character varying(100),
    fee numeric(18,2),
    feecalcresult character varying(1000),
    feecalcspecial character varying(100),
    feecalcspecials character varying(1000),
    feegroup character varying(1000),
    feeinfo1 character varying(1000),
    feeinfo2 character varying(1000),
    feeinfo3 character varying(1000),
    feemileage numeric(18,2),
    feeprovbeginhex character varying(100),
    feespare1 character varying(100),
    feespare2 character varying(100),
    feevehicletype character varying(100),
    gantryhex character varying(100),
    gantryhexopposite character varying(100),
    gantryid character varying(100),
    gantryordernum integer,
    gantrytype character varying(100),
    holidaystate character varying(100),
    hourbatchno character varying(100),
    keyversion character varying(100),
    lastgantryhex character varying(100),
    lastgantrytime timestamp(6) without time zone,
    matchstatus character varying(100),
    mediatype character varying(100),
    nocardtimesafter integer,
    nocardtimesbefore integer,
    obuelectrical integer,
    obuenddate character varying(20),
    obufeesumafter numeric(18,2),
    obufeesumbefore numeric(18,2),
    obuinfotyperead character varying(100),
    obuinfotypewrite character varying(100),
    obuissueid character varying(100),
    obulastgantryhex character varying(100),
    obulastgantrytime timestamp(6) without time zone,
    obumac character varying(100),
    obumileageafter numeric(18,2),
    obumileagebefore numeric(18,2),
    obupassstate character varying(100),
    obupayfeesumafter numeric(18,2),
    obupayfeesumbefore numeric(18,2),
    obuprovfeesumafter numeric(18,2),
    obuprovfeesumbefore numeric(18,2),
    obuprovpayfeesumafter numeric(18,2),
    obuprovpayfeesumbefore numeric(18,2),
    obuprovtradesuccnumafter integer,
    obuprovtradesuccnumbefore integer,
    obusign character varying(100),
    obusn character varying(100),
    obustartdate character varying(20),
    obustate character varying(100),
    obutotaltradesuccnumafter integer,
    obutotaltradesuccnumbefore integer,
    obutraderesult character varying(100),
    obuvehicleplate character varying(100),
    obuvehicletype character varying(100),
    obuversion character varying(100),
    params text,
    passid character varying(100),
    passstate character varying(100),
    pathfitflag character varying(100),
    payfee numeric(18,2),
    payfeegroup character varying(1000),
    pcrsuversion character varying(100),
    provminfee numeric(18,2),
    provincenumafter integer,
    provincenumbefore integer,
    ratecompute character varying(100),
    ratefitcount integer,
    rateversion character varying(100),
    readciphertextverify character varying(100),
    receivetime timestamp(6) without time zone,
    servicetype character varying(100),
    stationdbtime timestamp(6) without time zone,
    stationdealtime timestamp(6) without time zone,
    stationmatchtime timestamp(6) without time zone,
    stationvalidtime timestamp(6) without time zone,
    tac character varying(100),
    terminalno character varying(100),
    terminaltransno character varying(100),
    tollintervalid character varying(1000),
    tollintervalsign character varying(100),
    totalweight numeric(18,2),
    tradeid character varying(100),
    tradereadciphertext character varying(1000),
    traderesult character varying(100),
    tradetype character varying(100),
    tradewriteciphertext character varying(1000),
    transfee numeric(18,2),
    transno character varying(100),
    transtime timestamp(6) without time zone,
    transtype character varying(100),
    validstatus character varying(100),
    vehicleclass character varying(100),
    vehiclehight numeric(18,2),
    vehiclelength numeric(18,2),
    vehicleplate character varying(100),
    vehicleseat character varying(100),
    vehiclesign character varying(100),
    vehicletype character varying(100),
    vehicleusertype character varying(100),
    vehiclewidth numeric(18,2),
    verifycode character varying(100),
    load_time timestamp(6) without time zone,
    grade_level integer,
    readcipherverify character varying(1000),
    tradewritecipher character varying(1000),
    tradereadcipher character varying(1000),
    cid character varying(64)
);


--
-- Name: TABLE ods_lwzxsfsj_fee_records_01_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_records_01_legacy IS '收费记录表';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.algorithmidentifier; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.algorithmidentifier IS '算法标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.antennaid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.antennaid IS '天线ID编号(天线头编号)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.axlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.axlecount IS '车轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.balanceafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.balanceafter IS '交易后余额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.balancebefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.balancebefore IS '交易前余额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cardfeesumafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cardfeesumafter IS '本次交易后卡片累计金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cardfeesumbefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cardfeesumbefore IS '本次交易前卡片累计金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.computerorder; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.computerorder IS '控制器序号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.consumetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.consumetime IS '交易耗时（单位：ms）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cpucardid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cpucardid IS 'CPU卡编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cpucardtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cpucardtype IS 'CPU卡类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cpuenddate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cpuenddate IS 'CPU截止日期';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cpuissueid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cpuissueid IS 'CPU卡片发行方标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cpunetid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cpunetid IS 'CPU卡片网络编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cpustartdate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cpustartdate IS 'CPU起始日期';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cpuvehicleplate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cpuvehicleplate IS 'CPU 内车牌号码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cpuvehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cpuvehicletype IS 'CPU内车型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cpuversion; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cpuversion IS 'CPU用户卡版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.dealstatus; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.dealstatus IS '处理状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.discountfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.discountfee IS '优惠金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.discountfeegroup; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.discountfeegroup IS '优惠金额组合';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.enlanetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.enlanetype IS '入口车道类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.entime IS '进站时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.entolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.entolllaneid IS '进站收费站车道号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.entollstationhex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.entollstationhex IS '进站收费站hex编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.fee IS '费用';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feecalcresult; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feecalcresult IS '计费模块响应计费结果';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feecalcspecial; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feecalcspecial IS '计费接口特情值';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feecalcspecials; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feecalcspecials IS '计费特情值组合';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feegroup; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feegroup IS '交易金额组合';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feeinfo1; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feeinfo1 IS '计费信息1';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feeinfo2; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feeinfo2 IS '计费信息2';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feeinfo3; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feeinfo3 IS '计费信息3';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feemileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feemileage IS '收费里程';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feeprovbeginhex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feeprovbeginhex IS '本省计费起点';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feespare1; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feespare1 IS '计费协议保留字段1';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feespare2; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feespare2 IS '计费协议保留字段2';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.feevehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.feevehicletype IS '计费车型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.gantryhex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.gantryhex IS '门架Hex值';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.gantryhexopposite; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.gantryhexopposite IS '对向门架Hex值';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.gantryid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.gantryid IS '门架编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.gantryordernum; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.gantryordernum IS '门架顺序号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.gantrytype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.gantrytype IS '门架类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.holidaystate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.holidaystate IS '节假日状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.hourbatchno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.hourbatchno IS '小时批次号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.keyversion; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.keyversion IS '消费密钥版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.lastgantryhex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.lastgantryhex IS '上一个门架的hex编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.lastgantrytime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.lastgantrytime IS '通过上一个门架的时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.matchstatus; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.matchstatus IS '匹配状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.mediatype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.mediatype IS '通行介质类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.nocardtimesafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.nocardtimesafter IS '本次交易后累计无卡次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.nocardtimesbefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.nocardtimesbefore IS '本次交易前累计无卡次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuelectrical; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuelectrical IS 'OBU/CPC卡电量百分比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuenddate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuenddate IS 'OBU/CPC截止日期';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obufeesumafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obufeesumafter IS '本次交易后标签累计实收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obufeesumbefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obufeesumbefore IS '本次交易前标签累计实收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuinfotyperead; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuinfotyperead IS '读取标签入口信息类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuinfotypewrite; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuinfotypewrite IS '本次写入标签入口信息类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuissueid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuissueid IS 'OBU/CPC发行方标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obulastgantryhex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obulastgantryhex IS 'OBU中上一个门架HEX';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obulastgantrytime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obulastgantrytime IS 'OBU中通过上一个门架时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obumac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obumac IS 'OBU /CPC物理地址';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obumileageafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obumileageafter IS '本次交易后标签累计里程';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obumileagebefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obumileagebefore IS '本次交易前标签累计里程';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obupassstate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obupassstate IS '标签入口状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obupayfeesumafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obupayfeesumafter IS '本次交易后标签累计应收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obupayfeesumbefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obupayfeesumbefore IS '本次交易前标签累计应收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuprovfeesumafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuprovfeesumafter IS '本次交易后标签累计金额（省内）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuprovfeesumbefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuprovfeesumbefore IS '本次交易前标签累计金额 （省内）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuprovpayfeesumafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuprovpayfeesumafter IS '本次交易后标签累计应收金额（省内）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuprovpayfeesumbefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuprovpayfeesumbefore IS '本次交易前标签累计应收金额（省内）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuprovtradesuccnumafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuprovtradesuccnumafter IS '省内本次交易后标签累计写入成功数量';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuprovtradesuccnumbefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuprovtradesuccnumbefore IS '省内本次交易前标签累计写入成功数量';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obusign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obusign IS 'OBU 单/双片标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obusn; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obusn IS 'OBU/CPC序号编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obustartdate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obustartdate IS 'OBU/CPC起始日期';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obustate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obustate IS 'OBU/CPC状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obutotaltradesuccnumafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obutotaltradesuccnumafter IS '本次交易后标签累计写入成功总量';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obutotaltradesuccnumbefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obutotaltradesuccnumbefore IS '本次交易前标签累计写入成功总量';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obutraderesult; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obutraderesult IS '标签写入结果';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuvehicleplate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuvehicleplate IS 'obu车牌';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuvehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuvehicletype IS 'obu车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.obuversion; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.obuversion IS 'OBU/CPC版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.params; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.params IS '扩展参数(JSON)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.passid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.passid IS '通行id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.passstate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.passstate IS '通行状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.pathfitflag; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.pathfitflag IS '本次计费拟合结果标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.payfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.payfee IS '应收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.payfeegroup; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.payfeegroup IS '应收金额组合';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.pcrsuversion; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.pcrsuversion IS 'PC-RSU接口协议版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.provminfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.provminfee IS '本省累计通行金额参考';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.provincenumafter; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.provincenumafter IS '本次交易后累计省份数量';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.provincenumbefore; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.provincenumbefore IS '本次交易前累计省份数量';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.ratecompute; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.ratecompute IS '计费模块计费模式';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.ratefitcount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.ratefitcount IS '计费模块拟合点总数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.rateversion; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.rateversion IS '计费模块和计费参数版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.readciphertextverify; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.readciphertextverify IS '本次交易读取的EF04加密摘要验证结果';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.receivetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.receivetime IS '接收时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.servicetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.servicetype IS '交易的服务类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.stationdbtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.stationdbtime IS '门架后台入库时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.stationdealtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.stationdealtime IS '门架后台处理时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.stationmatchtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.stationmatchtime IS '门架后台匹配时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.stationvalidtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.stationvalidtime IS '门架后台去重时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.tac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.tac IS 'TAC码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.terminalno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.terminalno IS '终端机编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.terminaltransno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.terminaltransno IS 'PSAM卡脱机交易序列号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.tollintervalid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.tollintervalid IS '收费单元编号组合';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.tollintervalsign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.tollintervalsign IS '收费单元处理标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.totalweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.totalweight IS '车货总重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.tradeid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.tradeid IS '计费交易编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.tradereadciphertext; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.tradereadciphertext IS '本次交易读取的EF04加密摘要';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.traderesult; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.traderesult IS '卡片复合交易结果';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.tradetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.tradetype IS '交易类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.tradewriteciphertext; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.tradewriteciphertext IS '本次交易生成的EF04加密摘要';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.transfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.transfee IS '卡面扣费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.transno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.transno IS 'IC卡交易序号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.transtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.transtime IS '计费交易时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.transtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.transtype IS '交易类型标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.validstatus; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.validstatus IS '去重状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.vehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.vehicleclass IS '车种';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.vehiclehight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.vehiclehight IS '车高';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.vehiclelength; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.vehiclelength IS '车长';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.vehicleplate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.vehicleplate IS '车牌号+类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.vehicleseat; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.vehicleseat IS '车辆座位数/载重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.vehiclesign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.vehiclesign IS '车辆状态标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.vehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.vehicletype IS '车辆类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.vehicleusertype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.vehicleusertype IS '车辆用户类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.vehiclewidth; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.vehiclewidth IS '车宽';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.verifycode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.verifycode IS '校验码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.load_time IS '加载时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.grade_level IS '分类分级';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.readcipherverify; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.readcipherverify IS '本次交易读取的EF04加密摘要验证结果';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.tradewritecipher; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.tradewritecipher IS '本次交易生成的EF04加密摘要';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.tradereadcipher; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.tradereadcipher IS '本次交易读取的EF04加密摘要';


--
-- Name: COLUMN ods_lwzxsfsj_fee_records_01_legacy.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_records_01_legacy.cid IS 'cid';


--
-- Name: ods_lwzxsfsj_fee_station_enter_01; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_01 (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_station_enter_01_opt2_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone,
    receivetime timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    entry_station_id smallint,
    entry_lane_id smallint,
    vehicle_class smallint,
    vehicle_type smallint,
    axle_count smallint,
    en_weight integer,
    trans_fee integer,
    media_type smallint,
    lane_type smallint,
    trans_type smallint,
    oper_id integer,
    shift smallint,
    grade_level smallint,
    terminal_no bigint,
    terminal_trans_no bigint,
    plate character varying(16),
    cid uuid
);


--
-- Name: TABLE ods_lwzxsfsj_fee_station_enter_01; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_01 IS '收费站入口交易流水表（ODS）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.entime IS '入口时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.receivetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.receivetime IS '接收时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.load_time IS '数据加载时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.entry_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.entry_station_id IS '入口站标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.entry_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.entry_lane_id IS '入口车道号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.vehicle_class IS '车辆收费类别';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.vehicle_type IS '车型编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.axle_count IS '轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.trans_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.trans_fee IS '交易应收金额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.media_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.media_type IS '媒介类型（1=OBU 等，见 opt2_code_map）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.lane_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.lane_type IS '车道类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.trans_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.trans_type IS '交易类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.oper_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.oper_id IS '操作员编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.shift; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.shift IS '班次';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.grade_level IS '等级编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.terminal_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.terminal_no IS '终端机编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.terminal_trans_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.terminal_trans_no IS '终端交易流水号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_station_enter_01_big_id_not_null NOT NULL,
    cardid character varying(100),
    electricalpercentage integer,
    enaxlecount integer,
    entime timestamp(6) without time zone,
    entolllanehex character varying(100),
    entolllaneid character varying(100),
    entollstationid character varying(100),
    enweight numeric(18,2),
    id character varying(100),
    identifyvehicleid character varying(100),
    lanetype character varying(100),
    mediatype character varying(100),
    operid character varying(100),
    operationmedia character varying(100),
    params text,
    passid character varying(100),
    receivetime timestamp(6) without time zone,
    shift character varying(100),
    signstatus character varying(100),
    specialtype character varying(100),
    tac character varying(100),
    terminalno character varying(100),
    terminaltransno character varying(100),
    transfee numeric(18,2),
    transtype character varying(100),
    vcount integer,
    vehicleclass character varying(100),
    vehicleid character varying(100),
    vehiclesign character varying(100),
    vehiclesignid character varying(100),
    vehicletype character varying(100),
    load_time timestamp(6) without time zone,
    grade_level character varying(100),
    cid character varying(64)
);


--
-- Name: TABLE ods_lwzxsfsj_fee_station_enter_01_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy IS '收费站入口数据表';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.cardid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.cardid IS 'CPC卡或ETC卡的编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.electricalpercentage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.electricalpercentage IS '单片式OBU/CPC卡电量百分比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.enaxlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.enaxlecount IS '入站车轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.entime IS '入站时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.entolllanehex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.entolllanehex IS '入口车道hex';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.entolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.entolllaneid IS '入口车道id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.entollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.entollstationid IS '入口收费站编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.enweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.enweight IS '入口称重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.id IS 'ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.identifyvehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.identifyvehicleid IS '车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.lanetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.lanetype IS '车道类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.mediatype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.mediatype IS '介质类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.operid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.operid IS '操作id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.operationmedia; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.operationmedia IS '作业媒介';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.params; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.params IS '参数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.passid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.passid IS '通行id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.receivetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.receivetime IS '接收时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.shift; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.shift IS '工班号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.signstatus; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.signstatus IS '标记状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.specialtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.specialtype IS '特殊类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.tac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.tac IS 'TAC码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.terminalno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.terminalno IS '终端机编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.terminaltransno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.terminaltransno IS 'PSAM卡脱机交易序列号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.transfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.transfee IS '交易金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.transtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.transtype IS '交易类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.vcount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.vcount IS '总数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.vehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.vehicleclass IS '车种';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.vehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.vehicleid IS '车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.vehiclesign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.vehiclesign IS '车辆识别标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.vehiclesignid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.vehiclesignid IS '车牌识别流水号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.vehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.vehicletype IS '车辆类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.load_time IS '加载时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.grade_level IS '分类分级';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_legacy.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.cid IS 'cid';


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_lwzxsfsj_fee_station_enter_01_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_lwzxsfsj_fee_station_enter_01_big_id_seq OWNED BY jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy.big_id;


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_ext; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_station_enter_01_ext_opt2_big_id_not_null NOT NULL,
    card_id character varying(20),
    electrical_percentage smallint,
    special_type smallint,
    tac character varying(8),
    vcount smallint,
    vehicle_sign character varying(4),
    vehicle_sign_id character varying(37)
);


--
-- Name: TABLE ods_lwzxsfsj_fee_station_enter_01_ext; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext IS '收费站入口交易流水扩展表';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_ext.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_ext.card_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext.card_id IS '通行卡编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_ext.electrical_percentage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext.electrical_percentage IS 'OBU/卡片剩余电量百分比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_ext.special_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext.special_type IS '特殊车辆/事件类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_ext.tac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext.tac IS '交易验证码(TAC)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_ext.vcount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext.vcount IS '版本/记录计数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_ext.vehicle_sign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext.vehicle_sign IS '车辆特征签名';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_01_ext.vehicle_sign_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext.vehicle_sign_id IS '车辆特征标识ID';


--
-- Name: ods_lwzxsfsj_fee_station_enter_fusion_01; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01 (
    big_id bigint NOT NULL,
    cardid character varying(100),
    createtime timestamp(6) without time zone,
    electricalpercentage integer,
    enaxlecount integer,
    entime timestamp(6) without time zone,
    entolllanehex character varying(100),
    entolllaneid character varying(100),
    entollstationid character varying(100),
    enweight numeric(18,2),
    entranceid character varying(100),
    fusiondesc character varying(1000),
    fusionflag character varying(100),
    id character varying(100),
    identifyvehicleid character varying(100),
    identifyvehicleidcolor character varying(100),
    lanetype character varying(100),
    mediatype character varying(100),
    operid character varying(100),
    operationmedia character varying(100),
    params text,
    passid character varying(100),
    receivetime timestamp(6) without time zone,
    shift character varying(100),
    signstatus character varying(100),
    specialtype character varying(100),
    tac character varying(100),
    terminalno character varying(100),
    terminaltransno character varying(100),
    transfee numeric(18,2),
    transtype character varying(100),
    vcount integer,
    vehicleclass character varying(100),
    vehicleid character varying(100),
    vehicleidcolor character varying(100),
    vehiclesign character varying(100),
    vehiclesignid character varying(100),
    vehicletype character varying(100),
    vid character varying(100),
    load_time timestamp(6) without time zone,
    grade_level integer
);


--
-- Name: TABLE ods_lwzxsfsj_fee_station_enter_fusion_01; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01 IS '联网收费收费站入口融合数据';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.big_id IS '主键ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.cardid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.cardid IS 'CPC卡或ETC卡的编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.createtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.createtime IS '创建时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.electricalpercentage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.electricalpercentage IS '单片式OBU/CPC卡电量百分比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.enaxlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.enaxlecount IS '入站车轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.entime IS '进站时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.entolllanehex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.entolllanehex IS '入口车道hex';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.entolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.entolllaneid IS '进站收费站车道号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.entollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.entollstationid IS '入口收费站编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.enweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.enweight IS '入口称重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.entranceid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.entranceid IS '进入时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.fusiondesc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.fusiondesc IS '融合描述';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.fusionflag; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.fusionflag IS '融合标识,';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.id IS 'ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.identifyvehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.identifyvehicleid IS '车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.identifyvehicleidcolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.identifyvehicleidcolor IS '识别车辆颜色';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.lanetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.lanetype IS '车道类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.mediatype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.mediatype IS '通行介质类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.operid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.operid IS '操作id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.operationmedia; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.operationmedia IS '作业媒介';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.params; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.params IS '参数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.passid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.passid IS '通行id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.receivetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.receivetime IS '接收时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.shift; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.shift IS '工班号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.signstatus; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.signstatus IS '标记状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.specialtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.specialtype IS '特殊类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.tac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.tac IS 'TAC码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.terminalno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.terminalno IS '终端机编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.terminaltransno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.terminaltransno IS 'PSAM卡脱机交易序列号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.transfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.transfee IS '卡面扣费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.transtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.transtype IS '交易类型标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.vcount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.vcount IS '合计';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.vehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.vehicleclass IS '车种';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.vehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.vehicleid IS '车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.vehicleidcolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.vehicleidcolor IS '车牌颜色';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.vehiclesign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.vehiclesign IS '车辆状态标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.vehiclesignid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.vehiclesignid IS '车牌识别流水号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.vehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.vehicletype IS '车辆类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.vid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.vid IS '车牌号ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.load_time IS '加载时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_enter_fusion_01.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.grade_level IS '分类分级';


--
-- Name: ods_lwzxsfsj_fee_station_enter_fusion_01_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_lwzxsfsj_fee_station_enter_fusion_01_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01_big_id_seq OWNED BY jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01.big_id;


--
-- Name: ods_lwzxsfsj_fee_station_exit_01; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_01 (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_station_exit_01_opt2_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone,
    extime timestamp(6) without time zone,
    receivetime timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    entry_station_id smallint,
    entry_lane_id smallint,
    exit_station_id smallint,
    exit_lane_id smallint,
    vehicle_class smallint,
    vehicle_type smallint,
    axle_count smallint,
    en_weight integer,
    ex_weight integer,
    fee integer,
    pay_fee integer,
    trans_fee integer,
    discount_fee integer,
    fee_mileage integer,
    fee_rate integer,
    media_type smallint,
    lane_type smallint,
    trans_type smallint,
    trans_pay_type smallint,
    oper_id integer,
    shift smallint,
    grade_level smallint,
    province_count smallint,
    prov_trans_count smallint,
    terminal_no bigint,
    terminal_trans_no bigint,
    plate character varying(16),
    en_axle_count smallint,
    obu_id integer,
    obu_sn bytea,
    obu_mac bytea,
    cid uuid
);


--
-- Name: TABLE ods_lwzxsfsj_fee_station_exit_01; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_01 IS '收费站出口交易流水表（ODS）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.entime IS '入口时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.extime IS '出口时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.receivetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.receivetime IS '接收时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.load_time IS '数据加载时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.entry_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.entry_station_id IS '入口站标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.entry_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.entry_lane_id IS '入口车道号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.exit_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.exit_station_id IS '出口站标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.exit_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.exit_lane_id IS '出口车道号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.vehicle_class IS '车辆收费类别';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.vehicle_type IS '车型编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.axle_count IS '轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.ex_weight IS '出口重量';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.fee IS '交易费额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.pay_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.pay_fee IS '实付金额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.trans_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.trans_fee IS '交易应收金额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.discount_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.discount_fee IS '优惠金额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.fee_mileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.fee_mileage IS '计费里程(km)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.fee_rate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.fee_rate IS '费率';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.media_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.media_type IS '媒介类型（1=OBU 等，见 opt2_code_map）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.lane_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.lane_type IS '车道类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.trans_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.trans_type IS '交易类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.trans_pay_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.trans_pay_type IS '交易支付方式';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.oper_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.oper_id IS '操作员编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.shift; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.shift IS '班次';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.grade_level IS '等级编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.province_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.province_count IS '途经省份数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.prov_trans_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.prov_trans_count IS '省内交易次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.terminal_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.terminal_no IS '终端机编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.terminal_trans_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.terminal_trans_no IS '终端交易流水号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.en_axle_count IS '入口轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.obu_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.obu_id IS 'OBU标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.obu_sn; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.obu_sn IS 'OBU 序列号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.obu_mac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.obu_mac IS 'OBU MAC 地址';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: ods_lwzxsfsj_fee_station_exit_01_ext; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext (
    big_id bigint CONSTRAINT ods_lwzxsfsj_fee_station_exit_01_ext_opt2_big_id_not_null NOT NULL,
    actual_fee_class smallint,
    electrical_percentage smallint,
    en_vehicle_class smallint,
    fee_board_play smallint,
    identification smallint,
    media_no character varying(16),
    no_card_count smallint,
    obu_sign smallint,
    obu_total_amount integer,
    obu_total_discount_amount integer,
    pay_card_id character varying(16),
    pay_type smallint,
    prov_fee integer,
    short_fee integer,
    short_fee_mileage integer,
    spc_rate_version character varying(11),
    special_type smallint,
    split_province jsonb,
    tac character varying(8),
    vehicle_sign character varying(4),
    vehicle_sign_id character varying(37)
);


--
-- Name: TABLE ods_lwzxsfsj_fee_station_exit_01_ext; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext IS '收费站出口交易流水扩展表';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.actual_fee_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.actual_fee_class IS 'actual费用收费类别';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.electrical_percentage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.electrical_percentage IS 'OBU/卡片剩余电量百分比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.fee_board_play; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.fee_board_play IS '费显屏播报信息';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.identification; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.identification IS '识别结果编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.media_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.media_no IS '媒介(OBU/卡)编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.no_card_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.no_card_count IS '无卡通行次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.obu_sign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.obu_sign IS 'OBU 签名数据';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.obu_total_amount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.obu_total_amount IS 'OBU 交易总金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.obu_total_discount_amount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.obu_total_discount_amount IS 'OBU 累计优惠金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.pay_card_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.pay_card_id IS '支付卡标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.pay_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.pay_type IS '支付类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.prov_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.prov_fee IS '省内费额(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.short_fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.short_fee IS '短路径费额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.short_fee_mileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.short_fee_mileage IS '最短路径里程';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.spc_rate_version; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.spc_rate_version IS '特殊费率版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.special_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.special_type IS '特殊车辆/事件类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.split_province; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.split_province IS '拆分省份代码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.tac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.tac IS '交易验证码(TAC)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.vehicle_sign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.vehicle_sign IS '车辆特征签名';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_ext.vehicle_sign_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext.vehicle_sign_id IS '车辆特征标识ID';


--
-- Name: ods_lwzxsfsj_fee_station_exit_01_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy (
    big_id character varying(50) CONSTRAINT ods_lwzxsfsj_fee_station_exit_01_big_id_not_null NOT NULL,
    actualfeeclass character varying(1000),
    axlecount smallint,
    discountfee integer,
    electricalpercentage smallint,
    enaxlecount smallint,
    entime timestamp(6) without time zone,
    entolllanehex character varying(1000),
    entolllaneid character varying(1000),
    entollstationid character varying(1000),
    entollstationname character varying(1000),
    envehicleclass smallint,
    envehicleid character varying(1000),
    envehicletype smallint,
    enweight integer,
    entryoperatorid character varying(1000),
    extime timestamp(6) without time zone,
    extolllaneid character varying(1000),
    extollstationid character varying(1000),
    extollstationname character varying(1000),
    exvehicleclass smallint,
    exvehicleid character varying(1000),
    exvehicletype smallint,
    exweight integer,
    fee integer,
    feeboardplay character varying(1000),
    feemileage integer,
    feerate numeric(10,4),
    id character varying(1000),
    identification character varying(1000),
    identifyvehicleid character varying(1000),
    lanetype character varying(1000),
    mediano character varying(1000),
    mediatype character varying(1000),
    nocardcount smallint,
    obuid character varying(1000),
    obusign character varying(1000),
    obutotalamount integer,
    obutotaldiscountamount integer,
    operid character varying(1000),
    params character varying(1000),
    passid character varying(1000),
    paycardid character varying(1000),
    payfee integer,
    paytype character varying(1000),
    provfee integer,
    provtranscount smallint,
    provincecount smallint,
    receivetime timestamp(6) without time zone,
    shift character varying(1000),
    shortfee integer,
    shortfeemileage integer,
    signstatus character varying(1000),
    spcrateversion character varying(1000),
    specialtype character varying(1000),
    splitprovince text,
    tac character varying(1000),
    terminalno character varying(1000),
    terminaltransno character varying(1000),
    transfee integer,
    transpaytype character varying(1000),
    transtype character varying(1000),
    vehiclesign character varying(1000),
    vehiclesignid character varying(1000),
    load_time timestamp(6) without time zone,
    grade_level character varying(1000),
    cid character varying(64)
);


--
-- Name: TABLE ods_lwzxsfsj_fee_station_exit_01_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy IS 'ods_lwzxsfsj_fee_station_exit_01_legacy 业务表';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.actualfeeclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.actualfeeclass IS '实际计费方式';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.axlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.axlecount IS '车轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.discountfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.discountfee IS '优惠金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.electricalpercentage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.electricalpercentage IS '单片式OBU/CPC卡电量百分比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.enaxlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.enaxlecount IS '入站车轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.entime IS '进站时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.entolllanehex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.entolllanehex IS '入口车道hex';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.entolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.entolllaneid IS '进站收费站车道号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.entollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.entollstationid IS '入口收费站编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.entollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.entollstationname IS '入口收费站名称';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.envehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.envehicleclass IS '入口车种';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.envehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.envehicleid IS '入口车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.envehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.envehicletype IS '入口车型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.enweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.enweight IS '入口称重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.entryoperatorid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.entryoperatorid IS '入口操作人员id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.extime IS '出站时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.extolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.extolllaneid IS '出口车道号编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.extollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.extollstationid IS '出口收费站编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.extollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.extollstationname IS '出口收费站名称';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.exvehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.exvehicleclass IS '出口车种';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.exvehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.exvehicleid IS '出口车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.exvehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.exvehicletype IS '出口车型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.exweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.exweight IS '出口称重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.fee IS '费用';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.feeboardplay; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.feeboardplay IS '费显显示信息';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.feemileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.feemileage IS '收费里程';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.feerate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.feerate IS '交易金额占比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.id IS 'ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.identification; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.identification IS '开票标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.identifyvehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.identifyvehicleid IS '车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.lanetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.lanetype IS '车道类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.mediano; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.mediano IS '介质编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.mediatype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.mediatype IS '通行介质类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.nocardcount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.nocardcount IS '标签无卡累计次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.obuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.obuid IS 'OBU序号编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.obusign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.obusign IS 'OBU 单/双片标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.obutotalamount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.obutotalamount IS '0BU 总累计交易金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.obutotaldiscountamount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.obutotaldiscountamount IS 'OBU累计优惠后通行费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.operid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.operid IS '操作id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.params; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.params IS '参数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.passid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.passid IS '通行id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.paycardid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.paycardid IS '支付id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.payfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.payfee IS '应收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.paytype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.paytype IS '支付类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.provfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.provfee IS '省内通行费(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.provtranscount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.provtranscount IS '本省交易成功次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.provincecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.provincecount IS '通行省份个数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.receivetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.receivetime IS '接收时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.shift; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.shift IS '工班号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.shortfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.shortfee IS '最短收费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.shortfeemileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.shortfeemileage IS '最短路径里程数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.signstatus; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.signstatus IS '标记状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.spcrateversion; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.spcrateversion IS '全网最小费额费率版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.specialtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.specialtype IS '特殊类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.splitprovince; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.splitprovince IS '多条省内交易信息';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.tac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.tac IS 'TAC码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.terminalno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.terminalno IS '终端机编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.terminaltransno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.terminaltransno IS 'PSAM卡脱机交易序列号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.transfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.transfee IS '卡面扣费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.transpaytype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.transpaytype IS '交易支付类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.transtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.transtype IS '交易类型标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.vehiclesign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.vehiclesign IS '车辆状态标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.vehiclesignid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.vehiclesignid IS '车牌识别流水号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.load_time IS '加载时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.grade_level IS '分类分级';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_01_legacy.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy.cid IS 'cid';


--
-- Name: ods_lwzxsfsj_fee_station_exit_fusion_01; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01 (
    big_id bigint NOT NULL,
    actualfeeclass text,
    axlecount smallint,
    createtime timestamp(6) without time zone,
    discountfee integer,
    electricalpercentage smallint,
    enaxlecount smallint,
    entime timestamp(6) without time zone,
    entolllanehex text,
    entolllaneid text,
    entollstationid text,
    entollstationname text,
    envehicleclass smallint,
    envehicleid text,
    envehicleidcolor text,
    envehicletype smallint,
    enweight integer,
    entryoperatorid text,
    extime timestamp(6) without time zone,
    extolllaneid text,
    extollstationid text,
    extollstationname text,
    exvehicleclass smallint,
    exvehicleid text,
    exvehicletype smallint,
    exweight integer,
    exitid text,
    fee integer,
    feeboardplay text,
    feemileage integer,
    feerate numeric(10,4),
    fusiondesc text,
    fusionflag text,
    id text,
    identification text,
    identifyvehicleid text,
    identifyvehicleidcolor text,
    lanetype text,
    mediano text,
    mediatype text,
    nocardcount smallint,
    obuid text,
    obusign text,
    obutotalamount integer,
    obutotaldiscountamount integer,
    operid text,
    params text,
    passid text,
    paycardid text,
    payfee integer,
    paytype text,
    provfee integer,
    provtranscount smallint,
    provincecount smallint,
    receivetime timestamp(6) without time zone,
    shift text,
    shortfee integer,
    shortfeemileage integer,
    signstatus text,
    spcrateversion text,
    specialtype text,
    splitprovince text,
    tac text,
    terminalno text,
    terminaltransno text,
    transfee integer,
    transpaytype text,
    transtype text,
    vehiclesign text,
    vehiclesignid text,
    vid text NOT NULL,
    load_time timestamp(6) without time zone,
    grade_level integer
);


--
-- Name: TABLE ods_lwzxsfsj_fee_station_exit_fusion_01; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01 IS '联网收费收费站出口数据';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.actualfeeclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.actualfeeclass IS '实际计费方式';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.axlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.axlecount IS '车轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.createtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.createtime IS '创建时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.discountfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.discountfee IS '优惠金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.electricalpercentage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.electricalpercentage IS '单片式OBU/CPC卡电量百分比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.enaxlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.enaxlecount IS '入站车轴数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.entime IS '进站时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.entolllanehex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.entolllanehex IS '入口车道hex';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.entolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.entolllaneid IS '进站收费站车道号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.entollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.entollstationid IS '入口收费站编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.entollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.entollstationname IS '入口收费站名称';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.envehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.envehicleclass IS '入口车种';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.envehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.envehicleid IS '入口车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.envehicleidcolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.envehicleidcolor IS '入口车牌号+颜色';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.envehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.envehicletype IS '入口车型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.enweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.enweight IS '入口称重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.entryoperatorid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.entryoperatorid IS '入口操作人员id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.extime IS '出站时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.extolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.extolllaneid IS '出口车道号编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.extollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.extollstationid IS '出口收费站编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.extollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.extollstationname IS '出口收费站名称';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.exvehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.exvehicleclass IS '出口车种';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.exvehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.exvehicleid IS '出口车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.exvehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.exvehicletype IS '出口车型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.exweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.exweight IS '出口称重';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.exitid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.exitid IS '出口id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.fee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.fee IS '费用';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.feeboardplay; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.feeboardplay IS '费显显示信息';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.feemileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.feemileage IS '收费里程';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.feerate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.feerate IS '交易金额占比';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.fusiondesc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.fusiondesc IS '融合描述';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.fusionflag; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.fusionflag IS '融合标识,';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.id IS 'ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.identification; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.identification IS '开票标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.identifyvehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.identifyvehicleid IS '车牌号+车牌类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.identifyvehicleidcolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.identifyvehicleidcolor IS '车牌号+颜色';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.lanetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.lanetype IS '车道类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.mediano; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.mediano IS '介质编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.mediatype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.mediatype IS '通行介质类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.nocardcount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.nocardcount IS '标签无卡累计次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.obuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.obuid IS 'OBU序号编码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.obusign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.obusign IS 'OBU 单/双片标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.obutotalamount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.obutotalamount IS '0BU 总累计交易金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.obutotaldiscountamount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.obutotaldiscountamount IS 'OBU累计优惠后通行费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.operid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.operid IS '操作id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.params; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.params IS '参数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.passid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.passid IS '通行id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.paycardid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.paycardid IS '支付id';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.payfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.payfee IS '应收金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.paytype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.paytype IS '支付类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.provfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.provfee IS '省内通行费(分)';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.provtranscount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.provtranscount IS '本省交易成功次数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.provincecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.provincecount IS '通行省份个数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.receivetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.receivetime IS '接收时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.shift; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.shift IS '工班号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.shortfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.shortfee IS '最短收费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.shortfeemileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.shortfeemileage IS '最短路径里程数';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.signstatus; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.signstatus IS '标记状态';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.spcrateversion; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.spcrateversion IS '全网最小费额费率版本号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.specialtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.specialtype IS '特殊类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.splitprovince; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.splitprovince IS '多条省内交易信息';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.tac; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.tac IS 'TAC码';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.terminalno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.terminalno IS '终端机编号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.terminaltransno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.terminaltransno IS 'PSAM卡脱机交易序列号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.transfee; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.transfee IS '卡面扣费金额';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.transpaytype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.transpaytype IS '交易支付类型';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.transtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.transtype IS '交易类型标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.vehiclesign; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.vehiclesign IS '车辆状态标识';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.vehiclesignid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.vehiclesignid IS '车牌识别流水号';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.vid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.vid IS '车牌号ID';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.load_time IS '加载时间';


--
-- Name: COLUMN ods_lwzxsfsj_fee_station_exit_fusion_01.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.grade_level IS '分类分级';


--
-- Name: ods_lwzxsfsj_fee_station_exit_fusion_01_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_lwzxsfsj_fee_station_exit_fusion_01_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01_big_id_seq OWNED BY jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01.big_id;


--
-- Name: ods_raw_event_archive; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_raw_event_archive (
    big_id bigint CONSTRAINT ods_raw_event_archive_opt2_big_id_not_null NOT NULL,
    capture_time timestamp(6) without time zone,
    ingest_time timestamp(6) without time zone,
    created_at timestamp(6) without time zone,
    kafka_offset bigint,
    location_code integer,
    state_type smallint,
    source_table smallint,
    payload_codec smallint,
    kafka_topic smallint,
    kafka_partition smallint,
    plate_raw character varying(16),
    payload_z bytea,
    event_id uuid
);


--
-- Name: TABLE ods_raw_event_archive; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_raw_event_archive IS 'PG 侧原始流水归档表（sink.raw.archive 落库，区别于湖仓 Iceberg Bronze）';


--
-- Name: COLUMN ods_raw_event_archive.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_raw_event_archive.capture_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.capture_time IS '抓拍次';


--
-- Name: COLUMN ods_raw_event_archive.ingest_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.ingest_time IS '入湖/摄取时间';


--
-- Name: COLUMN ods_raw_event_archive.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.created_at IS '创建时间';


--
-- Name: COLUMN ods_raw_event_archive.kafka_offset; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.kafka_offset IS '来源 Kafka 位点';


--
-- Name: COLUMN ods_raw_event_archive.location_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.location_code IS '位置编码';


--
-- Name: COLUMN ods_raw_event_archive.state_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.state_type IS '轨迹点来源状态类型（ZdTrails:*）';


--
-- Name: COLUMN ods_raw_event_archive.source_table; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.source_table IS '来源表名';


--
-- Name: COLUMN ods_raw_event_archive.payload_codec; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.payload_codec IS '载荷压缩/编码格式';


--
-- Name: COLUMN ods_raw_event_archive.kafka_topic; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.kafka_topic IS '来源 Kafka 主题';


--
-- Name: COLUMN ods_raw_event_archive.kafka_partition; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.kafka_partition IS '来源 Kafka 分区号';


--
-- Name: COLUMN ods_raw_event_archive.plate_raw; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.plate_raw IS '原始未清洗车牌串（可能带颜色后缀）';


--
-- Name: COLUMN ods_raw_event_archive.payload_z; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.payload_z IS '压缩后的载荷二进制';


--
-- Name: COLUMN ods_raw_event_archive.event_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_raw_event_archive.event_id IS '事件唯一标识';


--
-- Name: ods_rt_szdn_snapshot_flow_addcode; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_addcode_opt2_big_id_not_null NOT NULL,
    snapshottime timestamp(6) without time zone,
    receivedtime timestamp(6) without time zone,
    loadtime timestamp(6) without time zone,
    lon integer,
    lat integer,
    device_ip integer,
    siteid smallint,
    gantry_id smallint,
    road_id smallint,
    section_id smallint,
    toll_id smallint,
    org_id integer,
    laneid smallint,
    plate_color smallint,
    plate_type smallint,
    plate_confidence smallint,
    car_brand smallint,
    car_color smallint,
    car_type smallint,
    direction smallint,
    gradelevel smallint,
    datasource smallint,
    cameratype smallint,
    plate character varying(16),
    datauuid uuid,
    snap_picture_path character varying(512)
);


--
-- Name: TABLE ods_rt_szdn_snapshot_flow_addcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode IS '门架牌识流水主表（ODS，去 dim 后直连 ODS 字典查询）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.snapshottime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.snapshottime IS '抓拍时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.receivedtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.receivedtime IS '接收时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.loadtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.loadtime IS '数据加载时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.lon; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.lon IS '经度（原始标定整数或浮点，视表约定）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.lat; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.lat IS '纬度（原始标定整数或浮点，视表约定）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.device_ip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.device_ip IS '设备 IP 地址';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.siteid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.siteid IS '站点编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.gantry_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.gantry_id IS '门架标识/编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.road_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.road_id IS '道路标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.section_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.section_id IS '路段内部标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.toll_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.toll_id IS '收费站内部标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.org_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.org_id IS '机构 ID';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.laneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.laneid IS '车道标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.plate_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.plate_color IS '车牌颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.plate_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.plate_type IS '车牌类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.plate_confidence; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.plate_confidence IS '车牌识别置信度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.car_brand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.car_brand IS '车辆brand';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.car_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.car_color IS '车辆颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.car_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.car_type IS '车辆类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.direction; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.direction IS '方向编码（0=上行/1=下行或按字典约定）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.gradelevel; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.gradelevel IS '等级编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.datasource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.datasource IS '数据源编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.cameratype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.cameratype IS '摄像机类型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.datauuid IS '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode.snap_picture_path; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode.snap_picture_path IS '抓拍图片存储路径';


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_abnormal; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal (
    big_id bigint NOT NULL,
    datasource character varying(128),
    cameratype character varying(128),
    deviceid character varying(128),
    gantrycode character varying(128),
    gantryname character varying(128),
    roadcode character varying(128),
    roadname character varying(128),
    sectioncode character varying(128),
    sectionname character varying(128),
    tollcode character varying(128),
    tollname character varying(128),
    orgcode character varying(128),
    orgname character varying(128),
    hexcode character varying(128),
    direction smallint,
    pileno character varying(128),
    lon numeric(9,6),
    lat numeric(9,6),
    deviceip character varying(128),
    siteid integer,
    laneid smallint,
    snapshottimeunix bigint,
    snapshottime timestamp(6) without time zone,
    receivedtimeunix bigint,
    receivedtime timestamp(6) without time zone,
    platenumber character varying(128),
    platecolor character varying(128),
    platecolorcode smallint,
    platetype character varying(128),
    platetypecode smallint,
    plateconfidence smallint,
    carbrand character varying(128),
    carcolor character varying(128),
    carcolorcode smallint,
    cartype character varying(128),
    cartypecode smallint,
    cardirection character varying(128),
    snappicturepath character varying(512),
    loadtime timestamp(6) without time zone,
    gradelevel smallint,
    datauuid character varying(50),
    reserve1 character varying(50),
    reserve2 character varying(50),
    reserve3 character varying(50),
    relaytime timestamp without time zone,
    relaytimeunix bigint
);


--
-- Name: TABLE ods_rt_szdn_snapshot_flow_addcode_abnormal; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal IS '门架牌识异常流水暂存表';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.datasource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.datasource IS '数据源编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.cameratype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.cameratype IS '摄像机类型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.deviceid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.deviceid IS '设备编码/ID';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.gantrycode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.gantrycode IS '门架编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.gantryname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.gantryname IS '门架名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.roadcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.roadcode IS '道路编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.roadname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.roadname IS '道路名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.sectioncode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.sectioncode IS '路段编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.sectionname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.sectionname IS '路段名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.tollcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.tollcode IS '收费站编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.tollname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.tollname IS '收费站名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.orgcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.orgcode IS '机构编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.orgname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.orgname IS '机构名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.hexcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.hexcode IS 'hex 编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.direction; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.direction IS '方向编码（0=上行/1=下行或按字典约定）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.pileno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.pileno IS '桩号文本';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.lon; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.lon IS '经度（原始标定整数或浮点，视表约定）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.lat; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.lat IS '纬度（原始标定整数或浮点，视表约定）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.deviceip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.deviceip IS '设备 IP 地址';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.siteid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.siteid IS '站点编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.laneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.laneid IS '车道标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.snapshottimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.snapshottimeunix IS '抓拍时间(Unix秒)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.snapshottime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.snapshottime IS '抓拍时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.receivedtimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.receivedtimeunix IS '接收时间(Unix秒)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.receivedtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.receivedtime IS '接收时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.platenumber; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.platenumber IS '车牌号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.platecolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.platecolor IS '车牌颜色码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.platecolorcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.platecolorcode IS '车牌颜色代码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.platetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.platetype IS '车牌类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.platetypecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.platetypecode IS '车牌类型代码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.plateconfidence; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.plateconfidence IS '车牌conf标识入口ce';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.carbrand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.carbrand IS '车辆品牌';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.carcolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.carcolor IS '车身颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.carcolorcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.carcolorcode IS '车身颜色代码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.cartype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.cartype IS '车型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.cartypecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.cartypecode IS '车型类型代码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.cardirection; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.cardirection IS '车辆方向编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.snappicturepath; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.snappicturepath IS '抓拍图片存储路径';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.loadtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.loadtime IS '数据加载时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.gradelevel; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.gradelevel IS '等级编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.datauuid IS '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.reserve1; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.reserve1 IS 'reserve1（ods_rt_szdn_snapshot_flow_addcode_abnormal 业务字段）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.reserve2; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.reserve2 IS 'reserve2（ods_rt_szdn_snapshot_flow_addcode_abnormal 业务字段）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.reserve3; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.reserve3 IS 'reserve3（ods_rt_szdn_snapshot_flow_addcode_abnormal 业务字段）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.relaytime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.relaytime IS '中继转发时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_abnormal.relaytimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.relaytimeunix IS '中继转发时间(Unix秒)';


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_abnormal_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_abnormal_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal_big_id_seq OWNED BY jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal.big_id;


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy (
    big_id character varying(50) CONSTRAINT ods_rt_szdn_snapshot_flow_addcode_big_id_not_null NOT NULL,
    datasource character varying(128),
    cameratype character varying(128),
    deviceid character varying(128),
    gantrycode character varying(128),
    gantryname character varying(128),
    roadcode character varying(128),
    roadname character varying(128),
    sectioncode character varying(128),
    sectionname character varying(128),
    tollcode character varying(128),
    tollname character varying(128),
    orgcode character varying(128),
    orgname character varying(128),
    hexcode character varying(128),
    direction smallint,
    pileno character varying(128),
    lon numeric(9,6),
    lat numeric(9,6),
    deviceip character varying(128),
    siteid integer,
    laneid smallint,
    snapshottimeunix bigint,
    snapshottime timestamp(6) without time zone,
    receivedtimeunix bigint,
    receivedtime timestamp(6) without time zone,
    platenumber character varying(128),
    platecolor character varying(128),
    platecolorcode smallint,
    platetype character varying(128),
    platetypecode smallint,
    plateconfidence smallint,
    carbrand character varying(128),
    carcolor character varying(128),
    carcolorcode smallint,
    cartype character varying(128),
    cartypecode smallint,
    cardirection character varying(128),
    snappicturepath character varying(512),
    loadtime timestamp(6) without time zone,
    gradelevel smallint,
    datauuid character varying(50),
    reserve3 character varying(50)
);


--
-- Name: TABLE ods_rt_szdn_snapshot_flow_addcode_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy IS '门架牌识流水 legacy 兼容视图/备份表';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.datasource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.datasource IS '数据类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.cameratype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.cameratype IS '设备类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.deviceid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.deviceid IS '设备编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.gantrycode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.gantrycode IS '门架编号（分离）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.gantryname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.gantryname IS '门架名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.roadcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.roadcode IS '所属路线编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.roadname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.roadname IS '所属路线名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.sectioncode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.sectioncode IS '所属路段编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.sectionname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.sectionname IS '所属路段名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.tollcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.tollcode IS '所属收费站编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.tollname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.tollname IS '所属收费站名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.orgcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.orgcode IS '所属管理中心机构编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.orgname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.orgname IS '所属管理中心机构名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.hexcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.hexcode IS '门架二进制编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.direction; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.direction IS '方向（0: 上行，1: 下行）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.pileno; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.pileno IS '桩号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.lon; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.lon IS '经度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.lat; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.lat IS '纬度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.deviceip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.deviceip IS '设备IP';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.siteid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.siteid IS '站点ID';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.laneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.laneid IS '车道编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.snapshottimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.snapshottimeunix IS '抓拍时间Unix格式';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.snapshottime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.snapshottime IS '抓拍时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.receivedtimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.receivedtimeunix IS '接收时间Unix格式';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.receivedtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.receivedtime IS '接收时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.platenumber; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.platenumber IS '车牌号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.platecolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.platecolor IS '车牌颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.platecolorcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.platecolorcode IS '车牌颜色编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.platetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.platetype IS '车牌类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.platetypecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.platetypecode IS '车牌类型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.plateconfidence; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.plateconfidence IS '车牌置信度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.carbrand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.carbrand IS '车辆品牌';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.carcolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.carcolor IS '车辆颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.carcolorcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.carcolorcode IS '车辆颜色编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.cartype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.cartype IS '车辆类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.cartypecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.cartypecode IS '车辆类型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.cardirection; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.cardirection IS '行驶方向';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.snappicturepath; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.snappicturepath IS '图片路径';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.loadtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.loadtime IS '加载时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.gradelevel; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.gradelevel IS '分类分级';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.datauuid IS 'uuid';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_addcode_legacy.reserve3; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy.reserve3 IS '备用字段';


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_provcapture_addcode_o_big_id_not_null NOT NULL,
    headcapturetime timestamp(6) without time zone,
    sidecapturetime timestamp(6) without time zone,
    tailcapturetime timestamp(6) without time zone,
    uploadtime timestamp(6) without time zone,
    loadtime timestamp(6) without time zone,
    lon integer,
    lat integer,
    device_ip integer,
    siteid smallint,
    gantry_id smallint,
    plate_color smallint,
    tail_plate_color smallint,
    speed smallint,
    car_model_code smallint,
    car_class smallint,
    axle_count smallint,
    car_weight smallint,
    car_length smallint,
    car_height smallint,
    wheel_base smallint,
    wheel_count smallint,
    head_lane smallint,
    tail_lane smallint,
    side_lane smallint,
    head_direction smallint,
    side_direction smallint,
    datasource smallint,
    result_type smallint,
    cover smallint,
    env_state smallint,
    avg_authority smallint,
    first_authority smallint,
    grade_level smallint,
    plate character varying(16),
    tail_plate character varying(16),
    guid uuid,
    datauuid uuid,
    special_vehicle smallint,
    side_scene_type smallint,
    head_scene_type smallint,
    head_image character varying(256),
    plate_image character varying(256),
    side_image character varying(256)
);


--
-- Name: TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode IS '省界抓拍流水主表（ODS）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.headcapturetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.headcapturetime IS '车头抓拍时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.sidecapturetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.sidecapturetime IS '侧面/尾部抓拍时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.tailcapturetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.tailcapturetime IS '车尾抓拍时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.uploadtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.uploadtime IS 'up载荷次';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.loadtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.loadtime IS '数据加载时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.lon; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.lon IS '经度（原始标定整数或浮点，视表约定）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.lat; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.lat IS '纬度（原始标定整数或浮点，视表约定）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.device_ip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.device_ip IS '设备 IP 地址';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.siteid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.siteid IS '站点编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.gantry_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.gantry_id IS '门架标识/编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.plate_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.plate_color IS '车牌颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.tail_plate_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.tail_plate_color IS '尾车牌颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.speed; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.speed IS '车速(km/h)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_model_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.car_model_code IS '车辆型号代码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.car_class IS '车辆类别';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.axle_count IS '轴数';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.car_weight IS '车重(kg)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_length; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.car_length IS '车长(mm)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_height; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.car_height IS '车高(mm)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.wheel_base; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.wheel_base IS '轴距';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.wheel_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.wheel_count IS '轮数';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.head_lane; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.head_lane IS '车头所在车道号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.tail_lane; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.tail_lane IS '车尾车道号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.side_lane; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.side_lane IS '侧面车道号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.head_direction; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.head_direction IS '车头方向角';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.side_direction; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.side_direction IS '侧向/尾部方向角';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.datasource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.datasource IS '数据源编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.result_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.result_type IS '结果类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.cover; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.cover IS '图片/封面标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.env_state; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.env_state IS '环境/状态标记';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.avg_authority; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.avg_authority IS '平均置信权威度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.first_authority; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.first_authority IS '首条权威记录标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.grade_level IS '等级编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.tail_plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.tail_plate IS '尾车牌号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.guid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.guid IS '设备侧辅助 GUID（不作 pointUuid 主键）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.datauuid IS '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.special_vehicle; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.special_vehicle IS '特殊车辆标记';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.side_scene_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.side_scene_type IS '侧面场景类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.head_scene_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.head_scene_type IS '车头场景类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.head_image; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.head_image IS '车头图片标识/地址';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.plate_image; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.plate_image IS '车牌图片地址/标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.side_image; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode.side_image IS '侧面图片地址';


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_provcapture_addcode_big_id_not_null NOT NULL,
    deviceip character varying(128),
    tailcapturetimeunix bigint,
    tailcapturetime timestamp(6) without time zone,
    extendattribute character varying(65533),
    smallsideimagewidth smallint,
    axletype character varying(128),
    smallsideimageheight smallint,
    platecolorcode smallint,
    platecolor character varying(128),
    cover character varying(128),
    averageauthoritative smallint,
    headlanecode smallint,
    specialvehicle smallint,
    carlength smallint,
    resulttype character varying(128),
    carhight smallint,
    carmodelscode smallint,
    carmodels character varying(128),
    laneposition character varying(128),
    firstauthoritative smallint,
    tailplateimageheight smallint,
    axlecount smallint,
    plateimagewidth smallint,
    specialclass character varying(128),
    tailplatenumber character varying(128),
    tailimage character varying(128),
    sidecapturetimeunix bigint,
    sidecapturetime timestamp(6) without time zone,
    sidelanecode smallint,
    wheelbase smallint,
    attached character varying(5000),
    wheelcount smallint,
    guid character varying(128),
    sideimagewidth smallint,
    plateimageheight smallint,
    datasource character varying(128),
    carclass character varying(128),
    gantryid character varying(128),
    smallsideimage character varying(128),
    headimageheight smallint,
    sidescenetypecode smallint,
    sidescenetype character varying(128),
    tailimagewidth smallint,
    envstate character varying(128),
    headscenetypecode smallint,
    headscenetype character varying(128),
    sidedrivingdirectioncode smallint,
    sidedrivingdirection character varying(128),
    sideimageheight smallint,
    speed character varying(128),
    tailplateimage character varying(128),
    headdrivingdirectioncode smallint,
    headdrivingdirection character varying(128),
    cartype character varying(128),
    plateimage character varying(128),
    changelane character varying(128),
    sideimage character varying(128),
    tailplateposition character varying(128),
    headimagewidth smallint,
    headimage character varying(128),
    carweight smallint,
    tailimageheight smallint,
    devicecode character varying(128),
    platenumber character varying(128),
    tailplatecolorcode smallint,
    tailplatecolor character varying(128),
    uploadtimeunix bigint,
    uploadtime timestamp(6) without time zone,
    impostoraxlecount smallint,
    taillanecode smallint,
    siteid smallint,
    headcapturetimeunix bigint,
    headcapturetime timestamp(6) without time zone,
    plateposition character varying(128),
    tailplateimagewidth smallint,
    loadtime timestamp(6) without time zone,
    gradelevel smallint,
    datauuid character varying(50),
    reserve1 character varying(50),
    reserve2 character varying(50),
    reserve3 character varying(50)
);


--
-- Name: TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy IS '省界抓拍';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.deviceip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.deviceip IS '设备 IP 地址';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailcapturetimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailcapturetimeunix IS '车尾抓拍时间(Unix秒)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailcapturetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailcapturetime IS '车尾抓拍时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.extendattribute; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.extendattribute IS '扩展属性键值';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.smallsideimagewidth; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.smallsideimagewidth IS '小图宽度(像素)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.axletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.axletype IS '轴型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.smallsideimageheight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.smallsideimageheight IS '小侧图高度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.platecolorcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.platecolorcode IS '车牌颜色编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.platecolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.platecolor IS '车牌颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.cover; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.cover IS '遮挡信息';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.averageauthoritative; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.averageauthoritative IS '平均可信度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headlanecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headlanecode IS '车头车道号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.specialvehicle; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.specialvehicle IS '特殊车辆标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carlength; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carlength IS '车长';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.resulttype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.resulttype IS '结果类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carhight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carhight IS '车高';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carmodelscode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carmodelscode IS '车型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carmodels; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carmodels IS '车型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.laneposition; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.laneposition IS '车道位置';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.firstauthoritative; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.firstauthoritative IS '首字可信度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplateimageheight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplateimageheight IS '车尾车牌图高度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.axlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.axlecount IS '车轴数';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.plateimagewidth; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.plateimagewidth IS '车牌图宽度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.specialclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.specialclass IS '特殊类别';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplatenumber; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplatenumber IS '车尾车牌号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailimage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailimage IS '车尾图路径';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidecapturetimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidecapturetimeunix IS '车身图采集时间(Unix时间戳)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidecapturetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidecapturetime IS '车身图采集时间(可读格式)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidelanecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidelanecode IS '车身车道号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.wheelbase; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.wheelbase IS '轴距';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.attached; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.attached IS '附加信息';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.wheelcount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.wheelcount IS '车轮数量';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.guid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.guid IS '全局唯一标识符';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sideimagewidth; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sideimagewidth IS '车身图宽度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.plateimageheight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.plateimageheight IS '车牌图高度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.datasource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.datasource IS '数据来源';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carclass IS '车辆分类';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.gantryid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.gantryid IS '门架编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.smallsideimage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.smallsideimage IS '小侧图路径';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headimageheight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headimageheight IS '车头图高度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidescenetypecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidescenetypecode IS '车侧拍摄场景编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidescenetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidescenetype IS '车侧拍摄场景';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailimagewidth; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailimagewidth IS '车尾图宽度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.envstate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.envstate IS '环境状态';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headscenetypecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headscenetypecode IS '车头拍摄场景编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headscenetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headscenetype IS '车头拍摄场景';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidedrivingdirectioncode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidedrivingdirectioncode IS '车侧行驶方向编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidedrivingdirection; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sidedrivingdirection IS '车侧行驶方向';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sideimageheight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sideimageheight IS '车身图高度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.speed; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.speed IS '车速';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplateimage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplateimage IS '车尾车牌图路径';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headdrivingdirectioncode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headdrivingdirectioncode IS '车头行驶方向编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headdrivingdirection; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headdrivingdirection IS '车头行驶方向';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.cartype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.cartype IS '车辆类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.plateimage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.plateimage IS '车牌图路径';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.changelane; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.changelane IS '变道信息';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sideimage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.sideimage IS '车身图路径';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplateposition; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplateposition IS '车尾车牌位置';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headimagewidth; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headimagewidth IS '车头图宽度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headimage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headimage IS '车头图路径';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.carweight IS '车重';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailimageheight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailimageheight IS '车尾图高度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.devicecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.devicecode IS '设备编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.platenumber; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.platenumber IS '车牌号码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplatecolorcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplatecolorcode IS '车尾车牌颜色编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplatecolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplatecolor IS '车尾车牌颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.uploadtimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.uploadtimeunix IS '上传时间(Unix时间戳)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.uploadtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.uploadtime IS '上传时间(可读格式)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.impostoraxlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.impostoraxlecount IS '假轴数';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.taillanecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.taillanecode IS '车尾车道号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.siteid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.siteid IS '站点ID';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headcapturetimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headcapturetimeunix IS '车头图采集时间(Unix时间戳)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headcapturetime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.headcapturetime IS '车头图采集时间(可读格式)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.plateposition; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.plateposition IS '车牌位置';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplateimagewidth; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.tailplateimagewidth IS '车尾车牌图宽度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.loadtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.loadtime IS '数据加载时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.gradelevel; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.gradelevel IS '等级编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.datauuid IS '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.reserve1; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.reserve1 IS 'reserve1（ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy 业务字段）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.reserve2; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.reserve2 IS 'reserve2（ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy 业务字段）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.reserve3; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.reserve3 IS 'reserve3（ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy 业务字段）';


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_big_id_seq OWNED BY jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy.big_id;


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_ext; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_provcapture_addcode_e_big_id_not_null NOT NULL,
    extend_attribute jsonb,
    attached jsonb,
    plate_image_width smallint,
    plate_image_height smallint,
    head_image_width smallint,
    head_image_height smallint,
    side_image_width smallint,
    side_image_height smallint
);


--
-- Name: TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode_ext; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext IS '省界抓拍流水扩展表';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.extend_attribute; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.extend_attribute IS '扩展属性键值';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.attached; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.attached IS '是否已挂载/附加';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.plate_image_width; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.plate_image_width IS '车牌图片宽度(像素)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.plate_image_height; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.plate_image_height IS '车牌图片高度(像素)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.head_image_width; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.head_image_width IS '车头图片宽度(像素)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.head_image_height; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.head_image_height IS '车头图片高度(像素)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.side_image_width; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.side_image_width IS '侧面图片宽度(像素)';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.side_image_height; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.side_image_height IS '侧面图片高度(像素)';


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_stationcapture_addco_big_id_not_null1 NOT NULL,
    snapshottime timestamp(6) without time zone,
    receivedtime timestamp(6) without time zone,
    loadtime timestamp(6) without time zone,
    toll_id smallint,
    org_id integer,
    device_ip integer,
    siteid smallint,
    laneid smallint,
    plate_color smallint,
    plate_type smallint,
    plate_confidence smallint,
    car_brand smallint,
    car_color smallint,
    car_type smallint,
    cardirection smallint,
    maindirection smallint,
    datasource smallint,
    cameratype smallint,
    gradelevel smallint,
    plate character varying(16),
    datauuid uuid,
    snap_picture_path character varying(512)
);


--
-- Name: TABLE ods_rt_szdn_snapshot_flow_stationcapture_addcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode IS '收费站抓拍流水主表（ODS）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.snapshottime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.snapshottime IS '抓拍时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.receivedtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.receivedtime IS '接收时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.loadtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.loadtime IS '数据加载时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.toll_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.toll_id IS '收费站内部标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.org_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.org_id IS '机构 ID';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.device_ip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.device_ip IS '设备 IP 地址';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.siteid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.siteid IS '站点编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.laneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.laneid IS '车道标识';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate_color IS '车牌颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate_type IS '车牌类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate_confidence; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate_confidence IS '车牌识别置信度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.car_brand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.car_brand IS '车辆brand';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.car_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.car_color IS '车辆颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.car_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.car_type IS '车辆类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.cardirection; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.cardirection IS '车辆方向编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.maindirection; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.maindirection IS '主线方向编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.datasource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.datasource IS '数据源编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.cameratype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.cameratype IS '摄像机类型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.gradelevel; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.gradelevel IS '等级编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.datauuid IS '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.snap_picture_path; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode.snap_picture_path IS '抓拍图片存储路径';


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy (
    big_id bigint CONSTRAINT ods_rt_szdn_snapshot_flow_stationcapture_addcod_big_id_not_null NOT NULL,
    datasource character varying(128),
    cameratype character varying(128),
    deviceid character varying(128),
    deviceip character varying(128),
    tollcode character varying(128),
    tollname character varying(128),
    orgcode bigint,
    siteid integer,
    laneid smallint,
    snapshottimeunix bigint,
    snapshottime timestamp(6) without time zone,
    receivedtimeunix bigint,
    receivedtime timestamp(6) without time zone,
    platenumber character varying(128),
    platecolorcode smallint,
    platecolor character varying(128),
    platetypecode smallint,
    platetype character varying(128),
    plateconfidence smallint,
    carbrand character varying(128),
    carcolorcode smallint,
    carcolor character varying(128),
    cartypecode smallint,
    cartype character varying(128),
    cardirectioncode smallint,
    cardirection character varying(128),
    snappicturepath character varying(512),
    loadtime timestamp(6) without time zone,
    gradelevel smallint,
    datauuid character varying(50),
    maindirection character varying(50),
    maindirectionname character varying(50),
    reserve3 character varying(50)
);


--
-- Name: TABLE ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy IS '收费站抓拍';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.datasource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.datasource IS '数据类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cameratype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cameratype IS '设备类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.deviceid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.deviceid IS '设备编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.deviceip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.deviceip IS '设备IP';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.tollcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.tollcode IS '收费站编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.tollname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.tollname IS '收费站名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.orgcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.orgcode IS '组织机构编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.siteid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.siteid IS '站点ID';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.laneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.laneid IS '车道编号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.snapshottimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.snapshottimeunix IS '抓拍时间Unix格式';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.snapshottime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.snapshottime IS '抓拍时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.receivedtimeunix; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.receivedtimeunix IS '接收时间Unix格式';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.receivedtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.receivedtime IS '接收时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platenumber; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platenumber IS '车牌号';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platecolorcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platecolorcode IS '车牌颜色编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platecolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platecolor IS '车牌颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platetypecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platetypecode IS '车牌类型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platetype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.platetype IS '车牌类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.plateconfidence; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.plateconfidence IS '车牌置信度';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.carbrand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.carbrand IS '车辆品牌';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.carcolorcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.carcolorcode IS '车辆颜色编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.carcolor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.carcolor IS '车辆颜色';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cartypecode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cartypecode IS '车辆类型编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cartype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cartype IS '车辆类型';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cardirectioncode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cardirectioncode IS '行驶方向编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cardirection; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.cardirection IS '行驶方向';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.snappicturepath; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.snappicturepath IS '图片路径';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.loadtime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.loadtime IS '加载时间';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.gradelevel; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.gradelevel IS '分类分级';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.datauuid IS '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.maindirection; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.maindirection IS '主线方向编码';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.maindirectionname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.maindirectionname IS '主线方向名称';


--
-- Name: COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.reserve3; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.reserve3 IS 'reserve3（ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy 业务字段）';


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode_big_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_big_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode_big_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_big_id_seq OWNED BY jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy.big_id;


--
-- Name: ods_szdn_gantry; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_gantry (
    id smallint NOT NULL,
    gantry_code character varying(256),
    gantry_name character varying(1020),
    road_code character varying(40),
    section_code character varying(200),
    toll_code character varying(200),
    org_code character varying(1020),
    hex_code character varying(400),
    direction character varying(4),
    pile_no character varying(200),
    lon character varying(1020),
    lat character varying(1020),
    remark character varying(1020),
    is_virtual character varying(4),
    mileage character varying(1020),
    boundary_gantry_type character varying(4),
    gantry_type character varying(4),
    city_code character varying(1020),
    district_name character varying(1020),
    belong_group character varying(4),
    gantry_code_merge character varying(256),
    gantry_name_alias character varying(1020),
    CONSTRAINT ods_szdn_gantry_id_positive CHECK ((id > 0))
);


--
-- Name: TABLE ods_szdn_gantry; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_gantry IS '门架信息表';


--
-- Name: COLUMN ods_szdn_gantry.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.id IS '主键（整型，smallint）';


--
-- Name: COLUMN ods_szdn_gantry.gantry_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.gantry_code IS '门架编号（分离）';


--
-- Name: COLUMN ods_szdn_gantry.gantry_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.gantry_name IS '门架名称';


--
-- Name: COLUMN ods_szdn_gantry.road_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.road_code IS '所属路线编码';


--
-- Name: COLUMN ods_szdn_gantry.section_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.section_code IS '所属路段编码';


--
-- Name: COLUMN ods_szdn_gantry.toll_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.toll_code IS '所属收费站编码';


--
-- Name: COLUMN ods_szdn_gantry.org_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.org_code IS '所属管理中心机构编码';


--
-- Name: COLUMN ods_szdn_gantry.hex_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.hex_code IS '门架二进制编号';


--
-- Name: COLUMN ods_szdn_gantry.direction; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.direction IS '方向（0: 上行，1: 下行）';


--
-- Name: COLUMN ods_szdn_gantry.pile_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.pile_no IS '桩号';


--
-- Name: COLUMN ods_szdn_gantry.lon; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.lon IS '经度';


--
-- Name: COLUMN ods_szdn_gantry.lat; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.lat IS '纬度';


--
-- Name: COLUMN ods_szdn_gantry.remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.remark IS '备注';


--
-- Name: COLUMN ods_szdn_gantry.is_virtual; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.is_virtual IS '是否虚门架（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_gantry.mileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.mileage IS '里程';


--
-- Name: COLUMN ods_szdn_gantry.boundary_gantry_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.boundary_gantry_type IS '边界门架类型（0：边界入口门架，1：边界出口门架）';


--
-- Name: COLUMN ods_szdn_gantry.gantry_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.gantry_type IS '门架类型（0：收费门架，1：交调门架）';


--
-- Name: COLUMN ods_szdn_gantry.city_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.city_code IS '城市编码';


--
-- Name: COLUMN ods_szdn_gantry.district_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.district_name IS '行政区名称';


--
-- Name: COLUMN ods_szdn_gantry.belong_group; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.belong_group IS '是否属于集团，0：否；1：是';


--
-- Name: COLUMN ods_szdn_gantry.gantry_code_merge; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.gantry_code_merge IS '门架编号';


--
-- Name: COLUMN ods_szdn_gantry.gantry_name_alias; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.gantry_name_alias IS '门架别名';


--
-- Name: ods_szdn_gantry_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_szdn_gantry_id_seq
    AS smallint
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_szdn_gantry_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_szdn_gantry_id_seq OWNED BY jl_data01.ods_szdn_gantry.id;


--
-- Name: ods_szdn_gantry_ip; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_gantry_ip (
    id integer NOT NULL,
    gantry_code character varying(64) NOT NULL,
    gantry_name character varying(128) NOT NULL,
    org_code character varying(64) NOT NULL,
    ip character varying(64) NOT NULL,
    brand character varying(64),
    type character varying(10),
    CONSTRAINT ods_szdn_gantry_ip_id_positive CHECK ((id > 0))
);


--
-- Name: TABLE ods_szdn_gantry_ip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_gantry_ip IS '省界设备ip表';


--
-- Name: COLUMN ods_szdn_gantry_ip.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.id IS '主键（整型，integer）';


--
-- Name: COLUMN ods_szdn_gantry_ip.gantry_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.gantry_code IS '门架编号';


--
-- Name: COLUMN ods_szdn_gantry_ip.gantry_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.gantry_name IS '门架名称';


--
-- Name: COLUMN ods_szdn_gantry_ip.org_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.org_code IS '机构编码';


--
-- Name: COLUMN ods_szdn_gantry_ip.ip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.ip IS '设备ip';


--
-- Name: COLUMN ods_szdn_gantry_ip.brand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.brand IS '车辆品牌';


--
-- Name: COLUMN ods_szdn_gantry_ip.type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.type IS '类型1是省界门架';


--
-- Name: ods_szdn_gantry_ip_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_szdn_gantry_ip_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_szdn_gantry_ip_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_szdn_gantry_ip_id_seq OWNED BY jl_data01.ods_szdn_gantry_ip.id;


--
-- Name: ods_szdn_province_border_vehicle_weight_newstructure; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_province_border_vehicle_weight_newstructure (
    big_id bigint CONSTRAINT ods_szdn_province_border_vehicle_weight_newstru_big_id_not_null NOT NULL,
    datauuid uuid,
    check_time timestamp(6) without time zone,
    load_time timestamp(6) without time zone,
    site_id smallint,
    location_id integer,
    lane_no smallint,
    plate_color smallint,
    plate_type smallint,
    vehicle_color smallint,
    vehicle_type smallint,
    vehicle_speed smallint,
    is_overweight boolean,
    axle_num smallint,
    over_weight integer,
    vehicle_weight integer,
    limit_weight integer,
    axle_model smallint,
    load_rate smallint,
    grade_level smallint,
    data_source smallint,
    data_type smallint,
    plate character varying(16),
    axle_weights_bin bytea,
    weighing_images jsonb
);


--
-- Name: TABLE ods_szdn_province_border_vehicle_weight_newstructure; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_province_border_vehicle_weight_newstructure IS '省界门架货车计重/治超称重流水表（ODS）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.datauuid IS '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.check_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.check_time IS '称重检测时间';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.load_time IS '数据加载时间';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.site_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.site_id IS '站点标识';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.location_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.location_id IS '标准位置 ID（去 dim 后回写）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.lane_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.lane_no IS '车道号';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.plate_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.plate_color IS '车牌颜色';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.plate_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.plate_type IS '车牌类型';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.vehicle_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.vehicle_color IS '车身颜色';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.vehicle_type IS '车型编码';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.vehicle_speed; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.vehicle_speed IS '车速(km/h)';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.is_overweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.is_overweight IS '是否超限超载';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.axle_num; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.axle_num IS '轴数';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.over_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.over_weight IS '超重吨数/超限重量';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.vehicle_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.vehicle_weight IS '车重(kg)';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.limit_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.limit_weight IS '核载/限载重量(kg)';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.axle_model; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.axle_model IS '轴型模型编码';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.load_rate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.load_rate IS '实载率（百分比/小数按码表约定）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.grade_level IS '等级编码';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.data_source; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.data_source IS '数据来源';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.data_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.data_type IS '数据类型';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.axle_weights_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.axle_weights_bin IS '各轴轴重二进制编码';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure.weighing_images; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure.weighing_images IS '称重抓拍图片集合';


--
-- Name: ods_szdn_province_border_vehicle_weight_newstructure_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy (
    "dataSource" character varying(50),
    "dataType" character varying(10),
    "plateNo" character varying(30),
    "siteId" character varying,
    location character varying(50),
    "driveNo" integer,
    "plateColor" character varying(20),
    "plateColorCode" character varying(20),
    "plateType" character varying(20),
    "plateTypeCode" character varying(20),
    "vehicleColor" character varying(20),
    "vehicleColorCode" character varying(20),
    "vehicleType" character varying(20),
    "vehicleTypeCode" character varying(20),
    "vehicleSpeed" integer,
    "isOverweight" integer,
    "axleNum" integer,
    "overWeight" integer,
    "vehicleWeight" integer,
    "limitWeight" integer,
    "checkTimeUnix" bigint,
    "checkTime" timestamp(6) without time zone,
    "axleModel" integer,
    "loadRate" double precision,
    "axleArray" character varying(2000),
    "weighingImagesArry" character varying(1000),
    load_time timestamp(6) without time zone,
    grade_level integer,
    datauuid character varying(50),
    reserve1 character varying(50),
    reserve2 character varying(50),
    reserve3 character varying(50)
);


--
-- Name: TABLE ods_szdn_province_border_vehicle_weight_newstructure_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy IS '省界称重';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."dataSource"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."dataSource" IS '数据来源';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."dataType"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."dataType" IS '数据类型';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateNo"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateNo" IS '车牌号';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."siteId"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."siteId" IS '站点ID';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy.location; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy.location IS '设备地点';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."driveNo"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."driveNo" IS '车道号';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateColor"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateColor" IS '车牌颜色索引';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateColorCode"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateColorCode" IS '车牌颜色代码';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateType"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateType" IS '车牌类型索引';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateTypeCode"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."plateTypeCode" IS '车牌类型代码';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleColor"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleColor" IS '车辆颜色代号';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleColorCode"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleColorCode" IS '车辆颜色代码';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleType"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleType" IS '车辆类型代号';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleTypeCode"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleTypeCode" IS '车辆类型代码';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleSpeed"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleSpeed" IS '车辆速度（km/h）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."isOverweight"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."isOverweight" IS '是否超载';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."axleNum"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."axleNum" IS '轴数';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."overWeight"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."overWeight" IS '超重量（KG）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleWeight"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."vehicleWeight" IS '重量（KG）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."limitWeight"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."limitWeight" IS '车辆限重（KG）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."checkTimeUnix"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."checkTimeUnix" IS '检测时间Unix格式';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."checkTime"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."checkTime" IS '检测时间';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."axleModel"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."axleModel" IS '轴型';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."loadRate"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."loadRate" IS '超载率';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."axleArray"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."axleArray" IS '轴型详细数据';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy."weighingImagesArry"; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy."weighingImagesArry" IS '图片数组';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy.load_time IS '加载时间';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy.grade_level IS '分类分级';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy.datauuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy.datauuid IS 'datauuid';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy.reserve1; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy.reserve1 IS 'reserve1（ods_szdn_province_border_vehicle_weight_newstructure_legacy 业务字段）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy.reserve2; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy.reserve2 IS 'reserve2（ods_szdn_province_border_vehicle_weight_newstructure_legacy 业务字段）';


--
-- Name: COLUMN ods_szdn_province_border_vehicle_weight_newstructure_legacy.reserve3; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy.reserve3 IS 'reserve3（ods_szdn_province_border_vehicle_weight_newstructure_legacy 业务字段）';


--
-- Name: ods_szdn_section; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_section (
    id smallint NOT NULL,
    road_code character varying(1020),
    road_name character varying(1020),
    section_code character varying(1020),
    section_name character varying(1020),
    start_pile_no double precision,
    end_pile_no double precision,
    org_code character varying(200),
    org_name character varying(1020),
    org_level_code character varying(200),
    org_category character varying(200),
    mileage double precision,
    open_date timestamp(0) without time zone,
    CONSTRAINT ods_szdn_section_id_positive CHECK ((id > 0))
);


--
-- Name: TABLE ods_szdn_section; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_section IS '路段信息表';


--
-- Name: COLUMN ods_szdn_section.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.id IS '主键（整型，smallint）';


--
-- Name: COLUMN ods_szdn_section.road_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.road_code IS '路线编码';


--
-- Name: COLUMN ods_szdn_section.road_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.road_name IS '路线名称';


--
-- Name: COLUMN ods_szdn_section.section_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.section_code IS '路段编码';


--
-- Name: COLUMN ods_szdn_section.section_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.section_name IS '路段名称';


--
-- Name: COLUMN ods_szdn_section.start_pile_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.start_pile_no IS '起点桩号';


--
-- Name: COLUMN ods_szdn_section.end_pile_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.end_pile_no IS '终点桩号';


--
-- Name: COLUMN ods_szdn_section.org_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.org_code IS '机构代码';


--
-- Name: COLUMN ods_szdn_section.org_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.org_name IS '机构名称';


--
-- Name: COLUMN ods_szdn_section.org_level_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.org_level_code IS '层级代码';


--
-- Name: COLUMN ods_szdn_section.org_category; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.org_category IS '机构分类';


--
-- Name: COLUMN ods_szdn_section.mileage; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.mileage IS '里程';


--
-- Name: COLUMN ods_szdn_section.open_date; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.open_date IS '通车日期';


--
-- Name: ods_szdn_section_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_szdn_section_id_seq
    AS smallint
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_szdn_section_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_szdn_section_id_seq OWNED BY jl_data01.ods_szdn_section.id;


--
-- Name: ods_szdn_service; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_service (
    id integer NOT NULL,
    road_code character varying(11),
    id_card character varying(30),
    service_code character varying(30),
    service_name character varying(50),
    pile_no character varying(10),
    direction character(1),
    org_name character varying(50),
    org_code character varying(100),
    longitude character varying(50) DEFAULT NULL::character varying,
    latitude character varying(50) DEFAULT NULL::character varying,
    business_date timestamp without time zone,
    parking_num integer,
    section_code character varying(255),
    section_name character varying(255),
    city_code character varying(255),
    district_name character varying(255),
    has_cross character(1),
    is_certain character(1),
    in_monitor_resource text,
    out_monitor_resource text,
    out_square_monitor_resource text,
    in_square_monitor_resource text,
    charge_num integer,
    food_service character(1),
    stay_service character(1),
    automobile_service character(1),
    supermarket_service character(1),
    gas_service character(1),
    wc_service character(1),
    contact character varying(255),
    company character varying(255),
    gas_contact character varying(255),
    parent_company character varying(255),
    service_alias_name character varying(255),
    CONSTRAINT ods_szdn_service_id_positive CHECK ((id > 0))
);


--
-- Name: TABLE ods_szdn_service; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_service IS '服务区信息表';


--
-- Name: COLUMN ods_szdn_service.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.id IS '主键（整型，integer）';


--
-- Name: COLUMN ods_szdn_service.road_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.road_code IS '路线编号';


--
-- Name: COLUMN ods_szdn_service.id_card; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.id_card IS '服务区业务唯一编号';


--
-- Name: COLUMN ods_szdn_service.service_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.service_code IS '服务区编码';


--
-- Name: COLUMN ods_szdn_service.service_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.service_name IS '服务区名称';


--
-- Name: COLUMN ods_szdn_service.pile_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.pile_no IS '桩号';


--
-- Name: COLUMN ods_szdn_service.direction; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.direction IS '方向（1：上行，2：下行）';


--
-- Name: COLUMN ods_szdn_service.org_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.org_name IS '机构名称（管理中心）';


--
-- Name: COLUMN ods_szdn_service.org_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.org_code IS '机构编码（管理中心）';


--
-- Name: COLUMN ods_szdn_service.longitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.longitude IS '经度';


--
-- Name: COLUMN ods_szdn_service.latitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.latitude IS '纬度';


--
-- Name: COLUMN ods_szdn_service.business_date; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.business_date IS '营业日期';


--
-- Name: COLUMN ods_szdn_service.parking_num; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.parking_num IS '车位数';


--
-- Name: COLUMN ods_szdn_service.section_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.section_code IS '所属路段';


--
-- Name: COLUMN ods_szdn_service.section_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.section_name IS '所属路段名称';


--
-- Name: COLUMN ods_szdn_service.city_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.city_code IS '城市编码';


--
-- Name: COLUMN ods_szdn_service.district_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.district_name IS '行政区名称';


--
-- Name: COLUMN ods_szdn_service.has_cross; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.has_cross IS '是否设置了卡口';


--
-- Name: COLUMN ods_szdn_service.is_certain; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.is_certain IS '是否确定数据';


--
-- Name: COLUMN ods_szdn_service.in_monitor_resource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.in_monitor_resource IS '入口监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_service.out_monitor_resource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.out_monitor_resource IS '出口监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_service.out_square_monitor_resource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.out_square_monitor_resource IS '外广场监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_service.in_square_monitor_resource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.in_square_monitor_resource IS '内广场监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_service.charge_num; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.charge_num IS '充电桩数';


--
-- Name: COLUMN ods_szdn_service.food_service; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.food_service IS '是否餐饮服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.stay_service; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.stay_service IS '是否提供住宿服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.automobile_service; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.automobile_service IS '是否提供汽修服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.supermarket_service; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.supermarket_service IS '是否提供超市服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.gas_service; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.gas_service IS '是否提供加油服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.wc_service; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.wc_service IS '是否提供厕所服务（0：否，1：是）';


--
-- Name: COLUMN ods_szdn_service.contact; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.contact IS '联系方式';


--
-- Name: COLUMN ods_szdn_service.company; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.company IS '单位';


--
-- Name: COLUMN ods_szdn_service.gas_contact; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.gas_contact IS '加油站联系方式';


--
-- Name: COLUMN ods_szdn_service.parent_company; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.parent_company IS '上级单位';


--
-- Name: COLUMN ods_szdn_service.service_alias_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.service_alias_name IS '服务区别名';


--
-- Name: ods_szdn_service_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_szdn_service_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_szdn_service_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_szdn_service_id_seq OWNED BY jl_data01.ods_szdn_service.id;


--
-- Name: ods_szdn_toll; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_toll (
    id smallint NOT NULL,
    road_code character varying(40),
    id_card character varying(256),
    toll_code character varying(200),
    toll_name character varying(1020),
    pile_no character varying(200),
    org_name character varying(1020),
    hex_code character varying(200),
    state_code character varying(200),
    org_code character varying(400),
    longitude character varying(200),
    latitude character varying(200),
    open_date timestamp(0) without time zone,
    toll_alias_name character varying(1020),
    in_monitor_resource text,
    lane_monitor_resource text,
    square_monitor_resource text,
    dynamic_monitor_resource text,
    toll_code_merge character varying(200),
    state_code_merge character varying(200),
    toll_name_merge character varying(1020),
    section_code character varying(1020),
    toll_org_code character varying(200),
    is_access character(1),
    CONSTRAINT ods_szdn_toll_id_positive CHECK ((id > 0))
);


--
-- Name: TABLE ods_szdn_toll; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_toll IS '收费站基础信息';


--
-- Name: COLUMN ods_szdn_toll.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.id IS '主键（整型，smallint）';


--
-- Name: COLUMN ods_szdn_toll.road_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.road_code IS '路线编号';


--
-- Name: COLUMN ods_szdn_toll.id_card; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.id_card IS '收费站业务唯一编码';


--
-- Name: COLUMN ods_szdn_toll.toll_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.toll_code IS '收费站编号（内部）';


--
-- Name: COLUMN ods_szdn_toll.toll_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.toll_name IS '收费站名称（内部）';


--
-- Name: COLUMN ods_szdn_toll.pile_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.pile_no IS '桩号';


--
-- Name: COLUMN ods_szdn_toll.org_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.org_name IS '所属机构名称';


--
-- Name: COLUMN ods_szdn_toll.hex_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.hex_code IS '收费站HEX编码';


--
-- Name: COLUMN ods_szdn_toll.state_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.state_code IS '国网编号（内部）';


--
-- Name: COLUMN ods_szdn_toll.org_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.org_code IS '机构编码';


--
-- Name: COLUMN ods_szdn_toll.longitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.longitude IS '经度';


--
-- Name: COLUMN ods_szdn_toll.latitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.latitude IS '纬度';


--
-- Name: COLUMN ods_szdn_toll.open_date; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.open_date IS '开通日期';


--
-- Name: COLUMN ods_szdn_toll.toll_alias_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.toll_alias_name IS '收费站别名';


--
-- Name: COLUMN ods_szdn_toll.in_monitor_resource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.in_monitor_resource IS '入口治超监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_toll.lane_monitor_resource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.lane_monitor_resource IS '车道抓拍监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_toll.square_monitor_resource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.square_monitor_resource IS '广场监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_toll.dynamic_monitor_resource; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.dynamic_monitor_resource IS '动环监控资源，多个以英文逗号分割';


--
-- Name: COLUMN ods_szdn_toll.toll_code_merge; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.toll_code_merge IS '收费站编号';


--
-- Name: COLUMN ods_szdn_toll.state_code_merge; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.state_code_merge IS '国网编号';


--
-- Name: COLUMN ods_szdn_toll.toll_name_merge; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.toll_name_merge IS '收费站名称';


--
-- Name: COLUMN ods_szdn_toll.section_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.section_code IS '所属路段编码';


--
-- Name: COLUMN ods_szdn_toll.toll_org_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.toll_org_code IS '收费站对应机构编码';


--
-- Name: COLUMN ods_szdn_toll.is_access; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.is_access IS '流水是否接入';


--
-- Name: ods_szdn_toll_hex; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_toll_hex (
    entolllanehex character varying(100),
    entollstationid character varying(100)
);


--
-- Name: TABLE ods_szdn_toll_hex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_toll_hex IS '收费站hex';


--
-- Name: COLUMN ods_szdn_toll_hex.entolllanehex; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll_hex.entolllanehex IS '收费站hex';


--
-- Name: COLUMN ods_szdn_toll_hex.entollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll_hex.entollstationid IS '收费站code';


--
-- Name: ods_szdn_toll_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_szdn_toll_id_seq
    AS smallint
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_szdn_toll_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_szdn_toll_id_seq OWNED BY jl_data01.ods_szdn_toll.id;


--
-- Name: ods_szdn_toll_station_ip; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_toll_station_ip (
    id integer NOT NULL,
    toll_code character varying(64) NOT NULL,
    toll_name character varying(128) NOT NULL,
    org_code character varying(64) NOT NULL,
    ip character varying(64) NOT NULL,
    brand character varying(64),
    CONSTRAINT ods_szdn_toll_station_ip_id_positive CHECK ((id > 0))
);


--
-- Name: TABLE ods_szdn_toll_station_ip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_toll_station_ip IS '收费站车道/设备 IP 映射字典表';


--
-- Name: COLUMN ods_szdn_toll_station_ip.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll_station_ip.id IS '主键（整型，integer）';


--
-- Name: COLUMN ods_szdn_toll_station_ip.toll_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll_station_ip.toll_code IS '收费站编码';


--
-- Name: COLUMN ods_szdn_toll_station_ip.toll_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll_station_ip.toll_name IS '收费站名称';


--
-- Name: COLUMN ods_szdn_toll_station_ip.org_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll_station_ip.org_code IS '机构编码';


--
-- Name: COLUMN ods_szdn_toll_station_ip.ip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll_station_ip.ip IS 'IP 地址';


--
-- Name: COLUMN ods_szdn_toll_station_ip.brand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll_station_ip.brand IS '车辆品牌';


--
-- Name: ods_szdn_toll_station_ip_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_szdn_toll_station_ip_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_szdn_toll_station_ip_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_szdn_toll_station_ip_id_seq OWNED BY jl_data01.ods_szdn_toll_station_ip.id;


--
-- Name: ods_yhgl_v_base_org; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_yhgl_v_base_org (
    id integer CONSTRAINT ods_yhgl_v_base_org_big_id_not_null NOT NULL,
    org_code character varying(400) NOT NULL,
    org_name character varying(800),
    org_short_name character varying(800),
    org_parent_id character varying(128),
    org_level_code character varying(400),
    org_is_virtual character varying(80),
    org_maintenance character varying(200),
    org_sequence integer,
    org_is_manager character varying(200),
    org_is_deleted character varying(80),
    org_category character varying(80),
    org_is_authorized character varying(80),
    org_address character varying(800),
    org_is_yh_autarky character varying(200),
    load_time timestamp(6) without time zone,
    grade_level smallint,
    CONSTRAINT ods_yhgl_v_base_org_id_positive CHECK ((id > 0))
);


--
-- Name: TABLE ods_yhgl_v_base_org; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_yhgl_v_base_org IS '机构信息';


--
-- Name: COLUMN ods_yhgl_v_base_org.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.id IS '主键（整型，integer，原 big_id）';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_code IS '机构代码';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_name IS '机构名称';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_short_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_short_name IS '机构简称';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_parent_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_parent_id IS '上级机构ID';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_level_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_level_code IS '层级代码';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_is_virtual; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_is_virtual IS '是否虚机构1：虚机构，0：非需机构';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_maintenance; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_maintenance IS '是否是养护类（1：是，0否）';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_sequence; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_sequence IS '机构顺序';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_is_manager; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_is_manager IS '是否管理单位，主要指是否是路段管理单位(1：是,0：否)';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_is_deleted; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_is_deleted IS '是否删除1：是0：否';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_category; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_category IS '机构分类01	集团02公司03管理中心10部门11所12服务区13养护区14站15项目办16信息中心17项目部99其它';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_is_authorized; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_is_authorized IS '是否授权机构1：是0：否';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_address; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_address IS '机构地址';


--
-- Name: COLUMN ods_yhgl_v_base_org.org_is_yh_autarky; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.org_is_yh_autarky IS '是自营养护单位';


--
-- Name: COLUMN ods_yhgl_v_base_org.load_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.load_time IS '加载时间';


--
-- Name: COLUMN ods_yhgl_v_base_org.grade_level; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_yhgl_v_base_org.grade_level IS '分类分级';


--
-- Name: ods_yhgl_v_base_org_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.ods_yhgl_v_base_org_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ods_yhgl_v_base_org_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.ods_yhgl_v_base_org_id_seq OWNED BY jl_data01.ods_yhgl_v_base_org.id;


--
-- Name: opt2_code_map; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.opt2_code_map (
    domain text NOT NULL,
    raw_value text NOT NULL,
    code smallint NOT NULL,
    note text
);


--
-- Name: TABLE opt2_code_map; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.opt2_code_map IS 'opt2 字典码值映射表（源系统码值到标准码值）';


--
-- Name: COLUMN opt2_code_map.domain; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_code_map.domain IS '业务域编码';


--
-- Name: COLUMN opt2_code_map.raw_value; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_code_map.raw_value IS '原始值';


--
-- Name: COLUMN opt2_code_map.code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_code_map.code IS '编码';


--
-- Name: COLUMN opt2_code_map.note; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_code_map.note IS '备注说明';


--
-- Name: opt2_id_alloc; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.opt2_id_alloc (
    table_name text NOT NULL,
    old_key text NOT NULL,
    new_big_id bigint NOT NULL,
    event_ts timestamp with time zone
);


--
-- Name: TABLE opt2_id_alloc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.opt2_id_alloc IS 'opt2 稳定 big_id 分配记录表';


--
-- Name: COLUMN opt2_id_alloc.table_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_id_alloc.table_name IS '表名';


--
-- Name: COLUMN opt2_id_alloc.old_key; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_id_alloc.old_key IS '迁移前旧业务键';


--
-- Name: COLUMN opt2_id_alloc.new_big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_id_alloc.new_big_id IS '映射后的新 big_id';


--
-- Name: COLUMN opt2_id_alloc.event_ts; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_id_alloc.event_ts IS '事件时间戳';


--
-- Name: opt2_id_map; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.opt2_id_map (
    table_name text NOT NULL,
    old_key text NOT NULL,
    new_big_id bigint NOT NULL,
    reason text
);


--
-- Name: TABLE opt2_id_map; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.opt2_id_map IS 'opt2 新旧业务主键映射表';


--
-- Name: COLUMN opt2_id_map.table_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_id_map.table_name IS '表名';


--
-- Name: COLUMN opt2_id_map.old_key; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_id_map.old_key IS '迁移前旧业务键';


--
-- Name: COLUMN opt2_id_map.new_big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_id_map.new_big_id IS '映射后的新 big_id';


--
-- Name: COLUMN opt2_id_map.reason; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_id_map.reason IS '原因';


--
-- Name: opt2_migration_progress; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.opt2_migration_progress (
    table_name text NOT NULL,
    legacy_rows bigint,
    opt2_rows bigint,
    checksum text,
    status text NOT NULL,
    finished_at timestamp with time zone DEFAULT now()
);


--
-- Name: TABLE opt2_migration_progress; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.opt2_migration_progress IS 'opt2/opt3 迁移批次进度记录表';


--
-- Name: COLUMN opt2_migration_progress.table_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_migration_progress.table_name IS '表名';


--
-- Name: COLUMN opt2_migration_progress.legacy_rows; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_migration_progress.legacy_rows IS 'legacy行s';


--
-- Name: COLUMN opt2_migration_progress.opt2_rows; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_migration_progress.opt2_rows IS 'opt2 迁移处理行数';


--
-- Name: COLUMN opt2_migration_progress.checksum; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_migration_progress.checksum IS '内容校验和';


--
-- Name: COLUMN opt2_migration_progress.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_migration_progress.status IS '状态';


--
-- Name: COLUMN opt2_migration_progress.finished_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_migration_progress.finished_at IS 'fin是否hed时间';


--
-- Name: opt2_unmapped; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.opt2_unmapped (
    table_name text NOT NULL,
    column_name text NOT NULL,
    raw_value text,
    row_count bigint,
    resolution text
);


--
-- Name: TABLE opt2_unmapped; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.opt2_unmapped IS 'opt2 去 dim 迁移未映射外键记录表';


--
-- Name: COLUMN opt2_unmapped.table_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_unmapped.table_name IS '表名';


--
-- Name: COLUMN opt2_unmapped.column_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_unmapped.column_name IS '列名';


--
-- Name: COLUMN opt2_unmapped.raw_value; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_unmapped.raw_value IS '原始值';


--
-- Name: COLUMN opt2_unmapped.row_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_unmapped.row_count IS '行数';


--
-- Name: COLUMN opt2_unmapped.resolution; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_unmapped.resolution IS '图片分辨率';


--
-- Name: opt2_validation_results; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.opt2_validation_results (
    seq bigint NOT NULL,
    check_name text NOT NULL,
    expected text,
    actual text,
    passed boolean NOT NULL,
    checked_at timestamp with time zone DEFAULT now()
);


--
-- Name: TABLE opt2_validation_results; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.opt2_validation_results IS 'opt2 数据迁移校验结果汇总表';


--
-- Name: COLUMN opt2_validation_results.seq; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_validation_results.seq IS '序号';


--
-- Name: COLUMN opt2_validation_results.check_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_validation_results.check_name IS '校验规则名称';


--
-- Name: COLUMN opt2_validation_results.expected; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_validation_results.expected IS '期望值';


--
-- Name: COLUMN opt2_validation_results.actual; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_validation_results.actual IS '实际值/实际扣费标识';


--
-- Name: COLUMN opt2_validation_results.passed; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_validation_results.passed IS '是否校验通过';


--
-- Name: COLUMN opt2_validation_results.checked_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.opt2_validation_results.checked_at IS '校验ed时间';


--
-- Name: opt2_validation_results_seq_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

ALTER TABLE jl_data01.opt2_validation_results ALTER COLUMN seq ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME jl_data01.opt2_validation_results_seq_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: schema_migration_log; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.schema_migration_log (
    version character varying(32) NOT NULL,
    applied_at timestamp(6) without time zone DEFAULT now() NOT NULL,
    note character varying(200)
);


--
-- Name: TABLE schema_migration_log; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.schema_migration_log IS 'SQL 结构迁移版本执行日志表';


--
-- Name: COLUMN schema_migration_log.version; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.schema_migration_log.version IS '版本号';


--
-- Name: COLUMN schema_migration_log.applied_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.schema_migration_log.applied_at IS 'applied时间';


--
-- Name: COLUMN schema_migration_log.note; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.schema_migration_log.note IS '备注说明';


--
-- Name: search_sync_outbox; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.search_sync_outbox (
    id bigint CONSTRAINT search_sync_outbox_opt2_id_not_null NOT NULL,
    event_time timestamp(6) without time zone,
    created_at timestamp(6) without time zone,
    sent_at timestamp(6) without time zone,
    table_name smallint,
    op smallint,
    schema_version smallint,
    status smallint,
    retry_count smallint,
    event_id uuid,
    pk character varying(40),
    last_error character varying(200),
    payload text
);


--
-- Name: TABLE search_sync_outbox; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.search_sync_outbox IS '搜索同步 Outbox 事件表（PG 事务内写事件，OutboxRelay 投递 Kafka）';


--
-- Name: COLUMN search_sync_outbox.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.id IS '主键标识';


--
-- Name: COLUMN search_sync_outbox.event_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.event_time IS '事件发生时间';


--
-- Name: COLUMN search_sync_outbox.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.created_at IS '创建时间';


--
-- Name: COLUMN search_sync_outbox.sent_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.sent_at IS '发送时间';


--
-- Name: COLUMN search_sync_outbox.table_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.table_name IS '表名';


--
-- Name: COLUMN search_sync_outbox.op; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.op IS '变更操作类型';


--
-- Name: COLUMN search_sync_outbox.schema_version; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.schema_version IS '消息结构版本号';


--
-- Name: COLUMN search_sync_outbox.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.status IS '状态';


--
-- Name: COLUMN search_sync_outbox.retry_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.retry_count IS '重试次数';


--
-- Name: COLUMN search_sync_outbox.event_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.event_id IS '事件唯一标识';


--
-- Name: COLUMN search_sync_outbox.pk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.pk IS 'pk（search_sync_outbox 业务字段）';


--
-- Name: COLUMN search_sync_outbox.last_error; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.last_error IS '最近一次错误信息';


--
-- Name: COLUMN search_sync_outbox.payload; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox.payload IS '业务消息载荷(JSON)';


--
-- Name: search_sync_outbox_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.search_sync_outbox_legacy (
    id bigint CONSTRAINT search_sync_outbox_id_not_null NOT NULL,
    event_id character varying(64) CONSTRAINT search_sync_outbox_event_id_not_null NOT NULL,
    table_name character varying(64) CONSTRAINT search_sync_outbox_table_name_not_null NOT NULL,
    pk character varying(100) CONSTRAINT search_sync_outbox_pk_not_null NOT NULL,
    op character varying(8) CONSTRAINT search_sync_outbox_op_not_null NOT NULL,
    event_time timestamp(6) without time zone CONSTRAINT search_sync_outbox_event_time_not_null NOT NULL,
    payload text,
    schema_version integer DEFAULT 1 CONSTRAINT search_sync_outbox_schema_version_not_null NOT NULL,
    status character varying(16) DEFAULT 'PENDING'::character varying CONSTRAINT search_sync_outbox_status_not_null NOT NULL,
    retry_count integer DEFAULT 0 CONSTRAINT search_sync_outbox_retry_count_not_null NOT NULL,
    last_error character varying(500),
    created_at timestamp(6) without time zone DEFAULT now() CONSTRAINT search_sync_outbox_created_at_not_null NOT NULL,
    sent_at timestamp(6) without time zone
);


--
-- Name: TABLE search_sync_outbox_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.search_sync_outbox_legacy IS 'legacy 搜索同步 Outbox 历史表';


--
-- Name: COLUMN search_sync_outbox_legacy.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.id IS '主键标识';


--
-- Name: COLUMN search_sync_outbox_legacy.event_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.event_id IS '事件唯一标识';


--
-- Name: COLUMN search_sync_outbox_legacy.table_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.table_name IS '表名';


--
-- Name: COLUMN search_sync_outbox_legacy.pk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.pk IS 'pk（search_sync_outbox_legacy 业务字段）';


--
-- Name: COLUMN search_sync_outbox_legacy.op; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.op IS '变更操作类型';


--
-- Name: COLUMN search_sync_outbox_legacy.event_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.event_time IS '事件发生时间';


--
-- Name: COLUMN search_sync_outbox_legacy.payload; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.payload IS '业务消息载荷(JSON)';


--
-- Name: COLUMN search_sync_outbox_legacy.schema_version; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.schema_version IS '消息结构版本号';


--
-- Name: COLUMN search_sync_outbox_legacy.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.status IS '状态';


--
-- Name: COLUMN search_sync_outbox_legacy.retry_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.retry_count IS '重试次数';


--
-- Name: COLUMN search_sync_outbox_legacy.last_error; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.last_error IS '最近一次错误信息';


--
-- Name: COLUMN search_sync_outbox_legacy.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.created_at IS '创建时间';


--
-- Name: COLUMN search_sync_outbox_legacy.sent_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.search_sync_outbox_legacy.sent_at IS '发送时间';


--
-- Name: zdata_location_dict; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_location_dict (
    id integer NOT NULL,
    type character varying(64) NOT NULL,
    name character varying(128),
    raw_code character varying(128) NOT NULL,
    standard_code character varying(128),
    roadcode character varying(128),
    roadname character varying(128),
    sectioncode character varying(128),
    sectionname character varying(128),
    tollcode character varying(128),
    tollname character varying(128),
    orgcode character varying(128),
    orgname character varying(128),
    created_at timestamp without time zone DEFAULT public.pg_systimestamp(),
    updated_at timestamp without time zone DEFAULT public.pg_systimestamp(),
    latitude numeric(20,17),
    longitude numeric(20,17),
    pile_no_k character varying(200),
    pile_no character varying(200),
    remark character varying(100),
    direction public.tinyint
);


--
-- Name: TABLE zdata_location_dict; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_location_dict IS '位置编码统一字典（locationCode 到经纬度/路段/桩号映射）';


--
-- Name: COLUMN zdata_location_dict.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.id IS '主键标识';


--
-- Name: COLUMN zdata_location_dict.type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.type IS '类型';


--
-- Name: COLUMN zdata_location_dict.name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.name IS '名称';


--
-- Name: COLUMN zdata_location_dict.raw_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.raw_code IS '原始位置编码（带类型前缀）';


--
-- Name: COLUMN zdata_location_dict.standard_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.standard_code IS '标准位置编码';


--
-- Name: COLUMN zdata_location_dict.roadcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.roadcode IS '道路编码';


--
-- Name: COLUMN zdata_location_dict.roadname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.roadname IS '道路名称';


--
-- Name: COLUMN zdata_location_dict.sectioncode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.sectioncode IS '路段编码';


--
-- Name: COLUMN zdata_location_dict.sectionname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.sectionname IS '路段名称';


--
-- Name: COLUMN zdata_location_dict.tollcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.tollcode IS '收费站编码';


--
-- Name: COLUMN zdata_location_dict.tollname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.tollname IS '收费站名称';


--
-- Name: COLUMN zdata_location_dict.orgcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.orgcode IS '机构编码';


--
-- Name: COLUMN zdata_location_dict.orgname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.orgname IS '机构名称';


--
-- Name: COLUMN zdata_location_dict.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.created_at IS '创建时间';


--
-- Name: COLUMN zdata_location_dict.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.updated_at IS '最后更新时间';


--
-- Name: COLUMN zdata_location_dict.latitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.latitude IS '纬度';


--
-- Name: COLUMN zdata_location_dict.longitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.longitude IS '经度';


--
-- Name: COLUMN zdata_location_dict.pile_no_k; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.pile_no_k IS '桩号公里数值';


--
-- Name: COLUMN zdata_location_dict.pile_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.pile_no IS '桩号文本（如 K456+794）';


--
-- Name: COLUMN zdata_location_dict.remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.remark IS '备注';


--
-- Name: COLUMN zdata_location_dict.direction; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_location_dict.direction IS '方向编码（0=上行/1=下行或按字典约定）';


--
-- Name: zdata_location_dict_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.zdata_location_dict_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: zdata_location_dict_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.zdata_location_dict_id_seq OWNED BY jl_data01.zdata_location_dict.id;


--
-- Name: zdata_trail_cid_anchor; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_cid_anchor (
    cid uuid NOT NULL,
    extime_anchor timestamp(6) without time zone NOT NULL,
    entime timestamp(6) without time zone,
    plate character varying(16),
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_cid_anchor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_cid_anchor IS '轨迹 cid 锚点：DELETE 时用 extime ∈ [extime_anchor-8d, extime_anchor+9d) 保证 extime 漂移也能命中旧行';


--
-- Name: COLUMN zdata_trail_cid_anchor.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_cid_anchor.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_cid_anchor.extime_anchor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_cid_anchor.extime_anchor IS '轨迹出口时间锚点（用于分区归属）';


--
-- Name: COLUMN zdata_trail_cid_anchor.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_cid_anchor.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_cid_anchor.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_cid_anchor.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_cid_anchor.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_cid_anchor.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting (
    big_id bigint CONSTRAINT zdata_trail_fitting_v3_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_v3_entime_not_null NOT NULL,
    extime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid CONSTRAINT zdata_trail_fitting_v3_cid_not_null NOT NULL,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_v3_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
)
PARTITION BY RANGE (entime);


--
-- Name: TABLE zdata_trail_fitting; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting IS '轨迹当前表 v3：按 entime 月分区（消除 extime 漂移导致的跨月删除），cid uuid 主键成分';


--
-- Name: COLUMN zdata_trail_fitting.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_legacy (
    cid text,
    enaxlecount smallint,
    entime timestamp without time zone,
    entolllaneid text,
    entollstationid text,
    entollstationname text,
    envehicleclass smallint,
    envehicleid text,
    envehicletype smallint,
    enweight integer,
    extime timestamp without time zone,
    extolllaneid text,
    extollstationid text,
    extollstationname text,
    exvehicleclass smallint,
    exvehicleid text,
    exvehicletype smallint,
    exweight integer,
    trailpoints text[] CONSTRAINT zdata_trail_fitting_trailpoints_not_null NOT NULL,
    trailtype integer
);


--
-- Name: TABLE zdata_trail_fitting_legacy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_legacy IS '车辆出入口拟合轨迹表（日分区，按 extime 分区）';


--
-- Name: COLUMN zdata_trail_fitting_legacy.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.cid IS '轨迹唯一标识（cid）';


--
-- Name: COLUMN zdata_trail_fitting_legacy.enaxlecount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.enaxlecount IS '入口车轴数';


--
-- Name: COLUMN zdata_trail_fitting_legacy.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_legacy.entolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.entolllaneid IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_legacy.entollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.entollstationid IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_legacy.entollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.entollstationname IS '入口收费站名称';


--
-- Name: COLUMN zdata_trail_fitting_legacy.envehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.envehicleclass IS '入口车型分类（收费车型）';


--
-- Name: COLUMN zdata_trail_fitting_legacy.envehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.envehicleid IS '入口车辆编号';


--
-- Name: COLUMN zdata_trail_fitting_legacy.envehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.envehicletype IS '入口车辆类型代码';


--
-- Name: COLUMN zdata_trail_fitting_legacy.enweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.enweight IS '入口称重（kg）';


--
-- Name: COLUMN zdata_trail_fitting_legacy.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.extime IS '出口时间（分区键）';


--
-- Name: COLUMN zdata_trail_fitting_legacy.extolllaneid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.extolllaneid IS '出口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_legacy.extollstationid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.extollstationid IS '出口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_legacy.extollstationname; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.extollstationname IS '出口收费站名称';


--
-- Name: COLUMN zdata_trail_fitting_legacy.exvehicleclass; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.exvehicleclass IS '出口车型分类（收费车型）';


--
-- Name: COLUMN zdata_trail_fitting_legacy.exvehicleid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.exvehicleid IS '出口车辆编号';


--
-- Name: COLUMN zdata_trail_fitting_legacy.exvehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.exvehicletype IS '出口车辆类型代码';


--
-- Name: COLUMN zdata_trail_fitting_legacy.exweight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.exweight IS '出口称重（kg）';


--
-- Name: COLUMN zdata_trail_fitting_legacy.trailpoints; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.trailpoints IS '拟合轨迹点集合';


--
-- Name: COLUMN zdata_trail_fitting_legacy.trailtype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_legacy.trailtype IS '轨迹类型';


--
-- Name: zdata_trail_fitting_v1; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_v1 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
)
PARTITION BY RANGE (extime);


--
-- Name: TABLE zdata_trail_fitting_v1; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_v1 IS '车辆历史轨迹拟合 legacy v1 归档表';


--
-- Name: COLUMN zdata_trail_fitting_v1.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_v1.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_v1.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_v1.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_v1.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_v1.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_v1.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_v1.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_v1.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v1.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v1.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_v1.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_v1.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_v1.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_v1.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_v1.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_v1.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_v1.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_v1.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.cid IS '轨迹唯一标识 uuid（md5(plateKey|最早点sourceKey) 的 128 位；首次发布后冻结，见 67/68 号）';


--
-- Name: COLUMN zdata_trail_fitting_v1.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.version_no IS '轨迹版本号：首次发布=1，补点/回填每次 +1；重放不递增';


--
-- Name: COLUMN zdata_trail_fitting_v1.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v1.updated_at IS '当前版本写入时间（version_no 递增时更新）';


--
-- Name: zdata_trail_fitting_legacy_cid; Type: VIEW; Schema: jl_data01; Owner: -
--

CREATE VIEW jl_data01.zdata_trail_fitting_legacy_cid AS
 SELECT big_id,
    extime,
    entime,
    en_station_id,
    ex_station_id,
    en_lane_id,
    ex_lane_id,
    en_axle_count,
    en_vehicle_class,
    ex_vehicle_class,
    en_vehicle_type,
    ex_vehicle_type,
    en_weight,
    ex_weight,
    trail_type,
    point_count,
    plate,
    trailpoints_bin,
    decode(replace((cid)::text, '-'::text, ''::text), 'hex'::text) AS cid,
    version_no,
    updated_at
   FROM jl_data01.zdata_trail_fitting_v1;


--
-- Name: VIEW zdata_trail_fitting_legacy_cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON VIEW jl_data01.zdata_trail_fitting_legacy_cid IS '兼容视图：把 cid 以迁移前的 bytea(16) 形态暴露，供未改造的旧读者过渡使用';


--
-- Name: zdata_trail_fitting_p20251001; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251001 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251001; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251001 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251001）';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251001.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251001.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251002; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251002 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251002; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251002 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251002）';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251002.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251002.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251003; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251003 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251003; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251003 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251003）';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251003.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251003.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251004; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251004 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251004; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251004 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251004）';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251004.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251004.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251005; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251005 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251005; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251005 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251005）';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251005.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251005.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251006; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251006 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251006; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251006 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251006）';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251006.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251006.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251007; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251007 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251007; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251007 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251007）';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251007.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251007.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251008; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251008 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251008; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251008 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251008）';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251008.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251008.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251009; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251009 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251009; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251009 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251009）';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251009.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251009.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251010; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251010 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251010; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251010 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251010）';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251010.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251010.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251011; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251011 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251011; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251011 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251011）';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251011.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251011.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251012; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251012 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251012; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251012 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251012）';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251012.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251012.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251013; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251013 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251013; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251013 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251013）';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251013.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251013.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251014; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251014 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251014; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251014 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251014）';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251014.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251014.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251015; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251015 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251015; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251015 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251015）';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251015.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251015.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251016; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251016 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251016; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251016 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251016）';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251016.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251016.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251017; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251017 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251017; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251017 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251017）';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251017.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251017.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251018; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251018 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251018; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251018 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251018）';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251018.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251018.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251019; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251019 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251019; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251019 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251019）';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251019.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251019.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251020; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251020 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251020; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251020 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251020）';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251020.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251020.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251021; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251021 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251021; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251021 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251021）';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251021.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251021.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251022; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251022 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251022; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251022 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251022）';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251022.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251022.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251023; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251023 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251023; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251023 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251023）';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251023.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251023.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251024; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251024 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251024; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251024 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251024）';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251024.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251024.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251025; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251025 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251025; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251025 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251025）';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251025.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251025.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251026; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251026 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251026; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251026 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251026）';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251026.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251026.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251027; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251027 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251027; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251027 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251027）';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251027.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251027.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251028; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251028 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251028; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251028 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251028）';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251028.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251028.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251029; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251029 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251029; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251029 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251029）';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251029.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251029.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251030; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251030 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251030; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251030 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251030）';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251030.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251030.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251031; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251031 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251031; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251031 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251031）';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251031.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251031.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251101; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251101 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251101; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251101 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251101）';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251101.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251101.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251102; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251102 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251102; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251102 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251102）';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251102.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251102.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251103; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251103 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251103; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251103 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251103）';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251103.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251103.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251104; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251104 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251104; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251104 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251104）';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251104.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251104.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251105; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251105 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251105; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251105 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251105）';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251105.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251105.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251106; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251106 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251106; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251106 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251106）';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251106.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251106.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251107; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251107 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251107; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251107 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251107）';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251107.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251107.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251108; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251108 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251108; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251108 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251108）';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251108.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251108.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251109; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251109 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251109; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251109 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251109）';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251109.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251109.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251110; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251110 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251110; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251110 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251110）';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251110.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251110.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251111; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251111 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251111; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251111 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251111）';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251111.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251111.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251112; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251112 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251112; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251112 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251112）';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251112.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251112.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251113; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251113 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251113; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251113 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251113）';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251113.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251113.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251114; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251114 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251114; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251114 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251114）';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251114.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251114.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251115; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251115 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251115; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251115 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251115）';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251115.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251115.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251116; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251116 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251116; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251116 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251116）';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251116.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251116.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251117; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251117 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251117; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251117 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251117）';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251117.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251117.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251118; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251118 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251118; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251118 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251118）';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251118.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251118.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251119; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251119 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251119; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251119 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251119）';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251119.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251119.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251120; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251120 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251120; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251120 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251120）';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251120.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251120.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251121; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251121 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251121; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251121 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251121）';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251121.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251121.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251122; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251122 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251122; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251122 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251122）';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251122.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251122.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251123; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251123 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251123; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251123 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251123）';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251123.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251123.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251124; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251124 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251124; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251124 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251124）';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251124.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251124.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251125; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251125 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251125; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251125 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251125）';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251125.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251125.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251126; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251126 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251126; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251126 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251126）';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251126.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251126.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251127; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251127 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251127; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251127 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251127）';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251127.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251127.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_p20251128; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p20251128 (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_p20251128; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_p20251128 IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_p20251128）';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_p20251128.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_p20251128.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_patch; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_patch (
    cid uuid NOT NULL,
    version_no integer NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    reason character varying(16) NOT NULL,
    added_points bytea NOT NULL,
    removed_count smallint NOT NULL,
    added_count smallint NOT NULL
)
PARTITION BY RANGE (created_at);


--
-- Name: TABLE zdata_trail_fitting_patch; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_patch IS '轨迹版本增量（补点审计）：added_points=codec v3 新增点；removed_count/added_count 为双向 delta';


--
-- Name: COLUMN zdata_trail_fitting_patch.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_patch.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_patch.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch.created_at IS '创建时间';


--
-- Name: COLUMN zdata_trail_fitting_patch.reason; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch.reason IS 'LATE_POINT / BACKFILL；REPLAY 不产版本';


--
-- Name: COLUMN zdata_trail_fitting_patch.added_points; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch.added_points IS '本次补增轨迹点二进制内容';


--
-- Name: COLUMN zdata_trail_fitting_patch.removed_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch.removed_count IS '本次移除轨迹点数';


--
-- Name: COLUMN zdata_trail_fitting_patch.added_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch.added_count IS '本次补增轨迹点数';


--
-- Name: zdata_trail_fitting_patch_p202611; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_patch_p202611 (
    cid uuid CONSTRAINT zdata_trail_fitting_patch_cid_not_null NOT NULL,
    version_no integer CONSTRAINT zdata_trail_fitting_patch_version_no_not_null NOT NULL,
    created_at timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_patch_created_at_not_null NOT NULL,
    reason character varying(16) CONSTRAINT zdata_trail_fitting_patch_reason_not_null NOT NULL,
    added_points bytea CONSTRAINT zdata_trail_fitting_patch_added_points_not_null NOT NULL,
    removed_count smallint CONSTRAINT zdata_trail_fitting_patch_removed_count_not_null NOT NULL,
    added_count smallint CONSTRAINT zdata_trail_fitting_patch_added_count_not_null NOT NULL
);


--
-- Name: TABLE zdata_trail_fitting_patch_p202611; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_patch_p202611 IS '轨迹版本增量（补点审计）：added_points=codec v3 新增点；removed_count/added_count 为双向 delta（分区 202611）';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202611.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202611.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202611.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202611.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202611.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202611.created_at IS '创建时间';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202611.reason; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202611.reason IS '原因';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202611.added_points; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202611.added_points IS '本次补增轨迹点二进制内容';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202611.removed_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202611.removed_count IS '本次移除轨迹点数';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202611.added_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202611.added_count IS '本次补增轨迹点数';


--
-- Name: zdata_trail_fitting_patch_p202612; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_patch_p202612 (
    cid uuid CONSTRAINT zdata_trail_fitting_patch_cid_not_null NOT NULL,
    version_no integer CONSTRAINT zdata_trail_fitting_patch_version_no_not_null NOT NULL,
    created_at timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_patch_created_at_not_null NOT NULL,
    reason character varying(16) CONSTRAINT zdata_trail_fitting_patch_reason_not_null NOT NULL,
    added_points bytea CONSTRAINT zdata_trail_fitting_patch_added_points_not_null NOT NULL,
    removed_count smallint CONSTRAINT zdata_trail_fitting_patch_removed_count_not_null NOT NULL,
    added_count smallint CONSTRAINT zdata_trail_fitting_patch_added_count_not_null NOT NULL
);


--
-- Name: TABLE zdata_trail_fitting_patch_p202612; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_patch_p202612 IS '轨迹版本增量（补点审计）：added_points=codec v3 新增点；removed_count/added_count 为双向 delta（分区 202612）';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202612.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202612.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202612.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202612.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202612.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202612.created_at IS '创建时间';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202612.reason; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202612.reason IS '原因';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202612.added_points; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202612.added_points IS '本次补增轨迹点二进制内容';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202612.removed_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202612.removed_count IS '本次移除轨迹点数';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202612.added_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202612.added_count IS '本次补增轨迹点数';


--
-- Name: zdata_trail_fitting_patch_p202701; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_patch_p202701 (
    cid uuid CONSTRAINT zdata_trail_fitting_patch_cid_not_null NOT NULL,
    version_no integer CONSTRAINT zdata_trail_fitting_patch_version_no_not_null NOT NULL,
    created_at timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_patch_created_at_not_null NOT NULL,
    reason character varying(16) CONSTRAINT zdata_trail_fitting_patch_reason_not_null NOT NULL,
    added_points bytea CONSTRAINT zdata_trail_fitting_patch_added_points_not_null NOT NULL,
    removed_count smallint CONSTRAINT zdata_trail_fitting_patch_removed_count_not_null NOT NULL,
    added_count smallint CONSTRAINT zdata_trail_fitting_patch_added_count_not_null NOT NULL
);


--
-- Name: TABLE zdata_trail_fitting_patch_p202701; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_patch_p202701 IS '轨迹版本增量（补点审计）：added_points=codec v3 新增点；removed_count/added_count 为双向 delta（分区 202701）';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202701.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202701.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202701.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202701.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202701.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202701.created_at IS '创建时间';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202701.reason; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202701.reason IS '原因';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202701.added_points; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202701.added_points IS '本次补增轨迹点二进制内容';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202701.removed_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202701.removed_count IS '本次移除轨迹点数';


--
-- Name: COLUMN zdata_trail_fitting_patch_p202701.added_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_p202701.added_count IS '本次补增轨迹点数';


--
-- Name: zdata_trail_fitting_patch_pdefault; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_patch_pdefault (
    cid uuid CONSTRAINT zdata_trail_fitting_patch_cid_not_null NOT NULL,
    version_no integer CONSTRAINT zdata_trail_fitting_patch_version_no_not_null NOT NULL,
    created_at timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_patch_created_at_not_null NOT NULL,
    reason character varying(16) CONSTRAINT zdata_trail_fitting_patch_reason_not_null NOT NULL,
    added_points bytea CONSTRAINT zdata_trail_fitting_patch_added_points_not_null NOT NULL,
    removed_count smallint CONSTRAINT zdata_trail_fitting_patch_removed_count_not_null NOT NULL,
    added_count smallint CONSTRAINT zdata_trail_fitting_patch_added_count_not_null NOT NULL
);


--
-- Name: TABLE zdata_trail_fitting_patch_pdefault; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_patch_pdefault IS '轨迹版本增量（补点审计）：added_points=codec v3 新增点；removed_count/added_count 为双向 delta（分区 default）';


--
-- Name: COLUMN zdata_trail_fitting_patch_pdefault.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_pdefault.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_patch_pdefault.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_pdefault.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_patch_pdefault.created_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_pdefault.created_at IS '创建时间';


--
-- Name: COLUMN zdata_trail_fitting_patch_pdefault.reason; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_pdefault.reason IS '原因';


--
-- Name: COLUMN zdata_trail_fitting_patch_pdefault.added_points; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_pdefault.added_points IS '本次补增轨迹点二进制内容';


--
-- Name: COLUMN zdata_trail_fitting_patch_pdefault.removed_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_pdefault.removed_count IS '本次移除轨迹点数';


--
-- Name: COLUMN zdata_trail_fitting_patch_pdefault.added_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch_pdefault.added_count IS '本次补增轨迹点数';


--
-- Name: zdata_trail_fitting_pdefault; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_pdefault (
    big_id bigint CONSTRAINT zdata_trail_fitting_opt2_big_id_not_null NOT NULL,
    extime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_opt2_extime_not_null NOT NULL,
    entime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_pdefault; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_pdefault IS '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）（分区/子表 zdata_trail_fitting_pdefault）';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_pdefault.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_pdefault.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_v3_p202509; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_v3_p202509 (
    big_id bigint CONSTRAINT zdata_trail_fitting_v3_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_v3_entime_not_null NOT NULL,
    extime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid CONSTRAINT zdata_trail_fitting_v3_cid_not_null NOT NULL,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_v3_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_v3_p202509; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_v3_p202509 IS '轨迹当前表 v3：按 entime 月分区（消除 extime 漂移导致的跨月删除），cid uuid 主键成分（分区 202509）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202509.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202509.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_v3_p202510; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_v3_p202510 (
    big_id bigint CONSTRAINT zdata_trail_fitting_v3_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_v3_entime_not_null NOT NULL,
    extime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid CONSTRAINT zdata_trail_fitting_v3_cid_not_null NOT NULL,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_v3_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_v3_p202510; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_v3_p202510 IS '轨迹当前表 v3：按 entime 月分区（消除 extime 漂移导致的跨月删除），cid uuid 主键成分（分区 202510）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202510.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202510.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_v3_p202511; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_v3_p202511 (
    big_id bigint CONSTRAINT zdata_trail_fitting_v3_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_v3_entime_not_null NOT NULL,
    extime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid CONSTRAINT zdata_trail_fitting_v3_cid_not_null NOT NULL,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_v3_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_v3_p202511; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_v3_p202511 IS '轨迹当前表 v3：按 entime 月分区（消除 extime 漂移导致的跨月删除），cid uuid 主键成分（分区 202511）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202511.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202511.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_v3_p202611; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_v3_p202611 (
    big_id bigint CONSTRAINT zdata_trail_fitting_v3_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_v3_entime_not_null NOT NULL,
    extime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid CONSTRAINT zdata_trail_fitting_v3_cid_not_null NOT NULL,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_v3_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_v3_p202611; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_v3_p202611 IS '轨迹当前表 v3：按 entime 月分区（消除 extime 漂移导致的跨月删除），cid uuid 主键成分（分区 202611）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202611.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202611.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_v3_p202612; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_v3_p202612 (
    big_id bigint CONSTRAINT zdata_trail_fitting_v3_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_v3_entime_not_null NOT NULL,
    extime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid CONSTRAINT zdata_trail_fitting_v3_cid_not_null NOT NULL,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_v3_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_v3_p202612; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_v3_p202612 IS '轨迹当前表 v3：按 entime 月分区（消除 extime 漂移导致的跨月删除），cid uuid 主键成分（分区 202612）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202612.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202612.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_v3_p202701; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_v3_p202701 (
    big_id bigint CONSTRAINT zdata_trail_fitting_v3_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_v3_entime_not_null NOT NULL,
    extime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid CONSTRAINT zdata_trail_fitting_v3_cid_not_null NOT NULL,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_v3_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_v3_p202701; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_v3_p202701 IS '轨迹当前表 v3：按 entime 月分区（消除 extime 漂移导致的跨月删除），cid uuid 主键成分（分区 202701）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_v3_p202701.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_p202701.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_fitting_v3_pdefault; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_v3_pdefault (
    big_id bigint CONSTRAINT zdata_trail_fitting_v3_big_id_not_null NOT NULL,
    entime timestamp(6) without time zone CONSTRAINT zdata_trail_fitting_v3_entime_not_null NOT NULL,
    extime timestamp(6) without time zone,
    en_station_id smallint,
    ex_station_id smallint,
    en_lane_id smallint,
    ex_lane_id smallint,
    en_axle_count smallint,
    en_vehicle_class smallint,
    ex_vehicle_class smallint,
    en_vehicle_type smallint,
    ex_vehicle_type smallint,
    en_weight integer,
    ex_weight integer,
    trail_type smallint,
    point_count smallint,
    plate character varying(16),
    trailpoints_bin bytea,
    cid uuid CONSTRAINT zdata_trail_fitting_v3_cid_not_null NOT NULL,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_v3_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: TABLE zdata_trail_fitting_v3_pdefault; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_fitting_v3_pdefault IS '轨迹当前表 v3：按 entime 月分区（消除 extime 漂移导致的跨月删除），cid uuid 主键成分（分区 default）';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.big_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.big_id IS '主键 ID（确定性生成的稳定 64 位整数）';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.en_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.en_station_id IS '入口收费站编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.ex_station_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.ex_station_id IS '出口收费站标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.en_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.en_lane_id IS '入口车道编号';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.ex_lane_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.ex_lane_id IS '出口车道标识';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.en_axle_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.en_axle_count IS '入口轴数';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.en_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.en_vehicle_class IS '入口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.ex_vehicle_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.ex_vehicle_class IS '出口车辆收费类别';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.en_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.en_vehicle_type IS '入口车型编码';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.ex_vehicle_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.ex_vehicle_type IS '出口车辆类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.en_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.en_weight IS '入口车货总重(kg)';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.ex_weight; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.ex_weight IS '出口重量';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.trail_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.trail_type IS '轨迹类型';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.point_count IS '轨迹点数量';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.plate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.plate IS '车牌号码（规范化车牌核心）';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.trailpoints_bin; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.trailpoints_bin IS '轨迹点二进制编码（TrailPointCodec v2）';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.cid IS '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.version_no IS '轨迹版本号（单调递增）';


--
-- Name: COLUMN zdata_trail_fitting_v3_pdefault.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_v3_pdefault.updated_at IS '最后更新时间';


--
-- Name: zdata_trail_tracks; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_tracks (
    uuid character varying(255),
    type smallint,
    point_count integer,
    plate_key character varying(255),
    enter_time timestamp(6) without time zone,
    exit_time timestamp(6) without time zone,
    trail_points text,
    create_time timestamp(6) without time zone DEFAULT now(),
    enter_locationcode character varying(255),
    exit_locationcode character varying(255)
);


--
-- Name: TABLE zdata_trail_tracks; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_tracks IS '轨迹数据表（分区父表，按 enter_time 月度分区，uuid 哈希分布）';


--
-- Name: COLUMN zdata_trail_tracks.uuid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.uuid IS '唯一标识符（分布键，用于保证轨迹全局唯一）';


--
-- Name: COLUMN zdata_trail_tracks.type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.type IS '轨迹类型（如 0=不完整, 1=完整，后续可扩展更多状态码）';


--
-- Name: COLUMN zdata_trail_tracks.point_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.point_count IS '轨迹点数量（记录该轨迹包含多少个点）';


--
-- Name: COLUMN zdata_trail_tracks.plate_key; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.plate_key IS '车牌唯一标识（可脱敏/加密存储，用于车辆关联）';


--
-- Name: COLUMN zdata_trail_tracks.enter_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.enter_time IS '进入时间（分区键，月度分区粒度）';


--
-- Name: COLUMN zdata_trail_tracks.exit_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.exit_time IS '离开时间（轨迹结束时间）';


--
-- Name: COLUMN zdata_trail_tracks.trail_points; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.trail_points IS '轨迹点集合，推荐存 JSON 格式，包含坐标/时间/速度等信息';


--
-- Name: COLUMN zdata_trail_tracks.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.create_time IS '记录创建时间（默认 NOW()，用于数据入库追踪）';


--
-- Name: COLUMN zdata_trail_tracks.enter_locationcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.enter_locationcode IS '进入位置code';


--
-- Name: COLUMN zdata_trail_tracks.exit_locationcode; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_tracks.exit_locationcode IS '离开位置code';


--
-- Name: zdata_trail_unfitting; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_unfitting (
    capturedate timestamp(0) without time zone NOT NULL,
    platenumber text NOT NULL,
    entime timestamp(6) without time zone,
    extime timestamp(6) without time zone,
    trailpoints text[],
    vehicletype integer
);


--
-- Name: TABLE zdata_trail_unfitting; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.zdata_trail_unfitting IS '轨迹拟合失败/未匹配记录暂存表';


--
-- Name: COLUMN zdata_trail_unfitting.capturedate; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_unfitting.capturedate IS '抓拍日期';


--
-- Name: COLUMN zdata_trail_unfitting.platenumber; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_unfitting.platenumber IS '车牌号';


--
-- Name: COLUMN zdata_trail_unfitting.entime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_unfitting.entime IS '入口时间';


--
-- Name: COLUMN zdata_trail_unfitting.extime; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_unfitting.extime IS '出口时间';


--
-- Name: COLUMN zdata_trail_unfitting.trailpoints; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_unfitting.trailpoints IS '轨迹点 JSON 串（解码后）';


--
-- Name: COLUMN zdata_trail_unfitting.vehicletype; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_unfitting.vehicletype IS '车型编码';


--
-- Name: zdata_trail_fitting_p20251001; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251001 FOR VALUES FROM ('2025-10-01 00:00:00') TO ('2025-10-02 00:00:00');


--
-- Name: zdata_trail_fitting_p20251002; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251002 FOR VALUES FROM ('2025-10-02 00:00:00') TO ('2025-10-03 00:00:00');


--
-- Name: zdata_trail_fitting_p20251003; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251003 FOR VALUES FROM ('2025-10-03 00:00:00') TO ('2025-10-04 00:00:00');


--
-- Name: zdata_trail_fitting_p20251004; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251004 FOR VALUES FROM ('2025-10-04 00:00:00') TO ('2025-10-05 00:00:00');


--
-- Name: zdata_trail_fitting_p20251005; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251005 FOR VALUES FROM ('2025-10-05 00:00:00') TO ('2025-10-06 00:00:00');


--
-- Name: zdata_trail_fitting_p20251006; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251006 FOR VALUES FROM ('2025-10-06 00:00:00') TO ('2025-10-07 00:00:00');


--
-- Name: zdata_trail_fitting_p20251007; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251007 FOR VALUES FROM ('2025-10-07 00:00:00') TO ('2025-10-08 00:00:00');


--
-- Name: zdata_trail_fitting_p20251008; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251008 FOR VALUES FROM ('2025-10-08 00:00:00') TO ('2025-10-09 00:00:00');


--
-- Name: zdata_trail_fitting_p20251009; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251009 FOR VALUES FROM ('2025-10-09 00:00:00') TO ('2025-10-10 00:00:00');


--
-- Name: zdata_trail_fitting_p20251010; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251010 FOR VALUES FROM ('2025-10-10 00:00:00') TO ('2025-10-11 00:00:00');


--
-- Name: zdata_trail_fitting_p20251011; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251011 FOR VALUES FROM ('2025-10-11 00:00:00') TO ('2025-10-12 00:00:00');


--
-- Name: zdata_trail_fitting_p20251012; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251012 FOR VALUES FROM ('2025-10-12 00:00:00') TO ('2025-10-13 00:00:00');


--
-- Name: zdata_trail_fitting_p20251013; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251013 FOR VALUES FROM ('2025-10-13 00:00:00') TO ('2025-10-14 00:00:00');


--
-- Name: zdata_trail_fitting_p20251014; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251014 FOR VALUES FROM ('2025-10-14 00:00:00') TO ('2025-10-15 00:00:00');


--
-- Name: zdata_trail_fitting_p20251015; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251015 FOR VALUES FROM ('2025-10-15 00:00:00') TO ('2025-10-16 00:00:00');


--
-- Name: zdata_trail_fitting_p20251016; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251016 FOR VALUES FROM ('2025-10-16 00:00:00') TO ('2025-10-17 00:00:00');


--
-- Name: zdata_trail_fitting_p20251017; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251017 FOR VALUES FROM ('2025-10-17 00:00:00') TO ('2025-10-18 00:00:00');


--
-- Name: zdata_trail_fitting_p20251018; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251018 FOR VALUES FROM ('2025-10-18 00:00:00') TO ('2025-10-19 00:00:00');


--
-- Name: zdata_trail_fitting_p20251019; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251019 FOR VALUES FROM ('2025-10-19 00:00:00') TO ('2025-10-20 00:00:00');


--
-- Name: zdata_trail_fitting_p20251020; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251020 FOR VALUES FROM ('2025-10-20 00:00:00') TO ('2025-10-21 00:00:00');


--
-- Name: zdata_trail_fitting_p20251021; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251021 FOR VALUES FROM ('2025-10-21 00:00:00') TO ('2025-10-22 00:00:00');


--
-- Name: zdata_trail_fitting_p20251022; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251022 FOR VALUES FROM ('2025-10-22 00:00:00') TO ('2025-10-23 00:00:00');


--
-- Name: zdata_trail_fitting_p20251023; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251023 FOR VALUES FROM ('2025-10-23 00:00:00') TO ('2025-10-24 00:00:00');


--
-- Name: zdata_trail_fitting_p20251024; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251024 FOR VALUES FROM ('2025-10-24 00:00:00') TO ('2025-10-25 00:00:00');


--
-- Name: zdata_trail_fitting_p20251025; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251025 FOR VALUES FROM ('2025-10-25 00:00:00') TO ('2025-10-26 00:00:00');


--
-- Name: zdata_trail_fitting_p20251026; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251026 FOR VALUES FROM ('2025-10-26 00:00:00') TO ('2025-10-27 00:00:00');


--
-- Name: zdata_trail_fitting_p20251027; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251027 FOR VALUES FROM ('2025-10-27 00:00:00') TO ('2025-10-28 00:00:00');


--
-- Name: zdata_trail_fitting_p20251028; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251028 FOR VALUES FROM ('2025-10-28 00:00:00') TO ('2025-10-29 00:00:00');


--
-- Name: zdata_trail_fitting_p20251029; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251029 FOR VALUES FROM ('2025-10-29 00:00:00') TO ('2025-10-30 00:00:00');


--
-- Name: zdata_trail_fitting_p20251030; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251030 FOR VALUES FROM ('2025-10-30 00:00:00') TO ('2025-10-31 00:00:00');


--
-- Name: zdata_trail_fitting_p20251031; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251031 FOR VALUES FROM ('2025-10-31 00:00:00') TO ('2025-11-01 00:00:00');


--
-- Name: zdata_trail_fitting_p20251101; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251101 FOR VALUES FROM ('2025-11-01 00:00:00') TO ('2025-11-02 00:00:00');


--
-- Name: zdata_trail_fitting_p20251102; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251102 FOR VALUES FROM ('2025-11-02 00:00:00') TO ('2025-11-03 00:00:00');


--
-- Name: zdata_trail_fitting_p20251103; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251103 FOR VALUES FROM ('2025-11-03 00:00:00') TO ('2025-11-04 00:00:00');


--
-- Name: zdata_trail_fitting_p20251104; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251104 FOR VALUES FROM ('2025-11-04 00:00:00') TO ('2025-11-05 00:00:00');


--
-- Name: zdata_trail_fitting_p20251105; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251105 FOR VALUES FROM ('2025-11-05 00:00:00') TO ('2025-11-06 00:00:00');


--
-- Name: zdata_trail_fitting_p20251106; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251106 FOR VALUES FROM ('2025-11-06 00:00:00') TO ('2025-11-07 00:00:00');


--
-- Name: zdata_trail_fitting_p20251107; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251107 FOR VALUES FROM ('2025-11-07 00:00:00') TO ('2025-11-08 00:00:00');


--
-- Name: zdata_trail_fitting_p20251108; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251108 FOR VALUES FROM ('2025-11-08 00:00:00') TO ('2025-11-09 00:00:00');


--
-- Name: zdata_trail_fitting_p20251109; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251109 FOR VALUES FROM ('2025-11-09 00:00:00') TO ('2025-11-10 00:00:00');


--
-- Name: zdata_trail_fitting_p20251110; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251110 FOR VALUES FROM ('2025-11-10 00:00:00') TO ('2025-11-11 00:00:00');


--
-- Name: zdata_trail_fitting_p20251111; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251111 FOR VALUES FROM ('2025-11-11 00:00:00') TO ('2025-11-12 00:00:00');


--
-- Name: zdata_trail_fitting_p20251112; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251112 FOR VALUES FROM ('2025-11-12 00:00:00') TO ('2025-11-13 00:00:00');


--
-- Name: zdata_trail_fitting_p20251113; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251113 FOR VALUES FROM ('2025-11-13 00:00:00') TO ('2025-11-14 00:00:00');


--
-- Name: zdata_trail_fitting_p20251114; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251114 FOR VALUES FROM ('2025-11-14 00:00:00') TO ('2025-11-15 00:00:00');


--
-- Name: zdata_trail_fitting_p20251115; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251115 FOR VALUES FROM ('2025-11-15 00:00:00') TO ('2025-11-16 00:00:00');


--
-- Name: zdata_trail_fitting_p20251116; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251116 FOR VALUES FROM ('2025-11-16 00:00:00') TO ('2025-11-17 00:00:00');


--
-- Name: zdata_trail_fitting_p20251117; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251117 FOR VALUES FROM ('2025-11-17 00:00:00') TO ('2025-11-18 00:00:00');


--
-- Name: zdata_trail_fitting_p20251118; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251118 FOR VALUES FROM ('2025-11-18 00:00:00') TO ('2025-11-19 00:00:00');


--
-- Name: zdata_trail_fitting_p20251119; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251119 FOR VALUES FROM ('2025-11-19 00:00:00') TO ('2025-11-20 00:00:00');


--
-- Name: zdata_trail_fitting_p20251120; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251120 FOR VALUES FROM ('2025-11-20 00:00:00') TO ('2025-11-21 00:00:00');


--
-- Name: zdata_trail_fitting_p20251121; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251121 FOR VALUES FROM ('2025-11-21 00:00:00') TO ('2025-11-22 00:00:00');


--
-- Name: zdata_trail_fitting_p20251122; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251122 FOR VALUES FROM ('2025-11-22 00:00:00') TO ('2025-11-23 00:00:00');


--
-- Name: zdata_trail_fitting_p20251123; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251123 FOR VALUES FROM ('2025-11-23 00:00:00') TO ('2025-11-24 00:00:00');


--
-- Name: zdata_trail_fitting_p20251124; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251124 FOR VALUES FROM ('2025-11-24 00:00:00') TO ('2025-11-25 00:00:00');


--
-- Name: zdata_trail_fitting_p20251125; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251125 FOR VALUES FROM ('2025-11-25 00:00:00') TO ('2025-11-26 00:00:00');


--
-- Name: zdata_trail_fitting_p20251126; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251126 FOR VALUES FROM ('2025-11-26 00:00:00') TO ('2025-11-27 00:00:00');


--
-- Name: zdata_trail_fitting_p20251127; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251127 FOR VALUES FROM ('2025-11-27 00:00:00') TO ('2025-11-28 00:00:00');


--
-- Name: zdata_trail_fitting_p20251128; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251128 FOR VALUES FROM ('2025-11-28 00:00:00') TO ('2025-11-29 00:00:00');


--
-- Name: zdata_trail_fitting_patch_p202611; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_patch ATTACH PARTITION jl_data01.zdata_trail_fitting_patch_p202611 FOR VALUES FROM ('2026-11-01 00:00:00') TO ('2026-12-01 00:00:00');


--
-- Name: zdata_trail_fitting_patch_p202612; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_patch ATTACH PARTITION jl_data01.zdata_trail_fitting_patch_p202612 FOR VALUES FROM ('2026-12-01 00:00:00') TO ('2027-01-01 00:00:00');


--
-- Name: zdata_trail_fitting_patch_p202701; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_patch ATTACH PARTITION jl_data01.zdata_trail_fitting_patch_p202701 FOR VALUES FROM ('2027-01-01 00:00:00') TO ('2027-02-01 00:00:00');


--
-- Name: zdata_trail_fitting_patch_pdefault; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_patch ATTACH PARTITION jl_data01.zdata_trail_fitting_patch_pdefault DEFAULT;


--
-- Name: zdata_trail_fitting_pdefault; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1 ATTACH PARTITION jl_data01.zdata_trail_fitting_pdefault DEFAULT;


--
-- Name: zdata_trail_fitting_v3_p202509; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202509 FOR VALUES FROM ('2025-09-01 00:00:00') TO ('2025-10-01 00:00:00');


--
-- Name: zdata_trail_fitting_v3_p202510; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202510 FOR VALUES FROM ('2025-10-01 00:00:00') TO ('2025-11-01 00:00:00');


--
-- Name: zdata_trail_fitting_v3_p202511; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202511 FOR VALUES FROM ('2025-11-01 00:00:00') TO ('2025-12-01 00:00:00');


--
-- Name: zdata_trail_fitting_v3_p202611; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202611 FOR VALUES FROM ('2026-11-01 00:00:00') TO ('2026-12-01 00:00:00');


--
-- Name: zdata_trail_fitting_v3_p202612; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202612 FOR VALUES FROM ('2026-12-01 00:00:00') TO ('2027-01-01 00:00:00');


--
-- Name: zdata_trail_fitting_v3_p202701; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202701 FOR VALUES FROM ('2027-01-01 00:00:00') TO ('2027-02-01 00:00:00');


--
-- Name: zdata_trail_fitting_v3_pdefault; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_pdefault DEFAULT;


--
-- Name: ods_cxzt_fwqclls_legacy big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_cxzt_fwqclls_legacy ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_cxzt_fwqclls_big_id_seq'::regclass);


--
-- Name: ods_lwsf_etc_split_result_gantry big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwsf_etc_split_result_gantry ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_lwsf_etc_split_result_gantry_big_id_seq'::regclass);


--
-- Name: ods_lwsf_ex_cross_cpc_waste big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwsf_ex_cross_cpc_waste ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_lwsf_ex_cross_cpc_waste_big_id_seq'::regclass);


--
-- Name: ods_lwsf_roadtoll_change_waste big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwsf_roadtoll_change_waste ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_lwsf_roadtoll_change_waste_big_id_seq'::regclass);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_legacy big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_lwzxsfsj_fee_station_enter_01_big_id_seq'::regclass);


--
-- Name: ods_lwzxsfsj_fee_station_enter_fusion_01 big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01 ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_lwzxsfsj_fee_station_enter_fusion_01_big_id_seq'::regclass);


--
-- Name: ods_lwzxsfsj_fee_station_exit_fusion_01 big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01 ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_lwzxsfsj_fee_station_exit_fusion_01_big_id_seq'::regclass);


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_abnormal big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal_big_id_seq'::regclass);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_big_id_seq'::regclass);


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_big_id_seq'::regclass);


--
-- Name: ods_szdn_gantry id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_gantry ALTER COLUMN id SET DEFAULT nextval('jl_data01.ods_szdn_gantry_id_seq'::regclass);


--
-- Name: ods_szdn_gantry_ip id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_gantry_ip ALTER COLUMN id SET DEFAULT nextval('jl_data01.ods_szdn_gantry_ip_id_seq'::regclass);


--
-- Name: ods_szdn_section id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_section ALTER COLUMN id SET DEFAULT nextval('jl_data01.ods_szdn_section_id_seq'::regclass);


--
-- Name: ods_szdn_service id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_service ALTER COLUMN id SET DEFAULT nextval('jl_data01.ods_szdn_service_id_seq'::regclass);


--
-- Name: ods_szdn_toll id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_toll ALTER COLUMN id SET DEFAULT nextval('jl_data01.ods_szdn_toll_id_seq'::regclass);


--
-- Name: ods_szdn_toll_station_ip id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_toll_station_ip ALTER COLUMN id SET DEFAULT nextval('jl_data01.ods_szdn_toll_station_ip_id_seq'::regclass);


--
-- Name: ods_yhgl_v_base_org id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_yhgl_v_base_org ALTER COLUMN id SET DEFAULT nextval('jl_data01.ods_yhgl_v_base_org_id_seq'::regclass);


--
-- Name: zdata_location_dict id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_location_dict ALTER COLUMN id SET DEFAULT nextval('jl_data01.zdata_location_dict_id_seq'::regclass);


--
-- Name: bronze_start_at bronze_start_at_pkey; Type: CONSTRAINT; Schema: ctl; Owner: -
--

ALTER TABLE ONLY ctl.bronze_start_at
    ADD CONSTRAINT bronze_start_at_pkey PRIMARY KEY (topic, partition_id);


--
-- Name: export_task export_task_pkey; Type: CONSTRAINT; Schema: ctl; Owner: -
--

ALTER TABLE ONLY ctl.export_task
    ADD CONSTRAINT export_task_pkey PRIMARY KEY (task_id);


--
-- Name: image_catalog image_catalog_pkey; Type: CONSTRAINT; Schema: ctl; Owner: -
--

ALTER TABLE ONLY ctl.image_catalog
    ADD CONSTRAINT image_catalog_pkey PRIMARY KEY (image_id);


--
-- Name: image_deletion_audit image_deletion_audit_pkey; Type: CONSTRAINT; Schema: ctl; Owner: -
--

ALTER TABLE ONLY ctl.image_deletion_audit
    ADD CONSTRAINT image_deletion_audit_pkey PRIMARY KEY (audit_id);


--
-- Name: ingest_audit ingest_audit_pkey; Type: CONSTRAINT; Schema: ctl; Owner: -
--

ALTER TABLE ONLY ctl.ingest_audit
    ADD CONSTRAINT ingest_audit_pkey PRIMARY KEY (audit_id);


--
-- Name: leader_epoch leader_epoch_pkey; Type: CONSTRAINT; Schema: ctl; Owner: -
--

ALTER TABLE ONLY ctl.leader_epoch
    ADD CONSTRAINT leader_epoch_pkey PRIMARY KEY (lock_name);


--
-- Name: pre_bronze_gap pre_bronze_gap_pkey; Type: CONSTRAINT; Schema: ctl; Owner: -
--

ALTER TABLE ONLY ctl.pre_bronze_gap
    ADD CONSTRAINT pre_bronze_gap_pkey PRIMARY KEY (gap_id);


--
-- Name: trail_revision trail_revision_pkey; Type: CONSTRAINT; Schema: ctl; Owner: -
--

ALTER TABLE ONLY ctl.trail_revision
    ADD CONSTRAINT trail_revision_pkey PRIMARY KEY (revision_id);


--
-- Name: dim_plate_color dim_plate_color_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_plate_color
    ADD CONSTRAINT dim_plate_color_pkey PRIMARY KEY (dict_type, code);


--
-- Name: ods_szdn_gantry_ip ods_szdn_gantry_ip_ip_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_gantry_ip
    ADD CONSTRAINT ods_szdn_gantry_ip_ip_pkey PRIMARY KEY (id);


--
-- Name: ods_szdn_service ods_szdn_service_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_service
    ADD CONSTRAINT ods_szdn_service_pkey PRIMARY KEY (id);


--
-- Name: ods_szdn_toll_station_ip ods_szdn_toll_station_ip_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_toll_station_ip
    ADD CONSTRAINT ods_szdn_toll_station_ip_pkey PRIMARY KEY (id);


--
-- Name: opt2_code_map opt2_code_map_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.opt2_code_map
    ADD CONSTRAINT opt2_code_map_pkey PRIMARY KEY (domain, raw_value);


--
-- Name: opt2_id_alloc opt2_id_alloc_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.opt2_id_alloc
    ADD CONSTRAINT opt2_id_alloc_pkey PRIMARY KEY (table_name, old_key);


--
-- Name: opt2_id_map opt2_id_map_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.opt2_id_map
    ADD CONSTRAINT opt2_id_map_pkey PRIMARY KEY (table_name, old_key);


--
-- Name: opt2_migration_progress opt2_migration_progress_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.opt2_migration_progress
    ADD CONSTRAINT opt2_migration_progress_pkey PRIMARY KEY (table_name);


--
-- Name: opt2_validation_results opt2_validation_results_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.opt2_validation_results
    ADD CONSTRAINT opt2_validation_results_pkey PRIMARY KEY (seq);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_ext pk_opt2_enter_ext; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext
    ADD CONSTRAINT pk_opt2_enter_ext PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_station_exit_01_ext pk_opt2_exit_ext; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext
    ADD CONSTRAINT pk_opt2_exit_ext PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_records_01_ext pk_opt2_fee_ext; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_records_01_ext
    ADD CONSTRAINT pk_opt2_fee_ext PRIMARY KEY (big_id);


--
-- Name: ods_cxzt_fwqclls pk_opt2_flow_cxzt; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_cxzt_fwqclls
    ADD CONSTRAINT pk_opt2_flow_cxzt PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01 pk_opt2_flow_enter; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_station_enter_01
    ADD CONSTRAINT pk_opt2_flow_enter PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_station_exit_01 pk_opt2_flow_exit; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_station_exit_01
    ADD CONSTRAINT pk_opt2_flow_exit PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_records_01 pk_opt2_flow_fee; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_records_01
    ADD CONSTRAINT pk_opt2_flow_fee PRIMARY KEY (big_id);


--
-- Name: ods_rt_szdn_snapshot_flow_addcode pk_opt2_flow_gantry; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_addcode
    ADD CONSTRAINT pk_opt2_flow_gantry PRIMARY KEY (big_id);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode pk_opt2_flow_prov; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode
    ADD CONSTRAINT pk_opt2_flow_prov PRIMARY KEY (big_id);


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode pk_opt2_flow_station; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode
    ADD CONSTRAINT pk_opt2_flow_station PRIMARY KEY (big_id);


--
-- Name: ods_szdn_province_border_vehicle_weight_newstructure pk_opt2_flow_weight; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_province_border_vehicle_weight_newstructure
    ADD CONSTRAINT pk_opt2_flow_weight PRIMARY KEY (big_id);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_ext pk_opt2_prov_ext; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext
    ADD CONSTRAINT pk_opt2_prov_ext PRIMARY KEY (big_id);


--
-- Name: ods_raw_event_archive pk_opt2_raw_archive; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_raw_event_archive
    ADD CONSTRAINT pk_opt2_raw_archive PRIMARY KEY (big_id);


--
-- Name: search_sync_outbox pk_opt2_sync_outbox; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.search_sync_outbox
    ADD CONSTRAINT pk_opt2_sync_outbox PRIMARY KEY (id);


--
-- Name: zdata_trail_fitting_v1 pk_opt2_trail_fitting; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1
    ADD CONSTRAINT pk_opt2_trail_fitting PRIMARY KEY (big_id, extime);


--
-- Name: dwd_lczt_fwqjcxx ry.dwd_lczt_fwqjcxx; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dwd_lczt_fwqjcxx
    ADD CONSTRAINT "ry.dwd_lczt_fwqjcxx" PRIMARY KEY (agent_pk);


--
-- Name: ods_lwzxsfsj_fee_gantry_fusion_01 ry.ods_lwzxsfsj_fee_gantry_fusion_01; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_gantry_fusion_01
    ADD CONSTRAINT "ry.ods_lwzxsfsj_fee_gantry_fusion_01" PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_records_01_legacy ry.ods_lwzxsfsj_fee_records_01; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_records_01_legacy
    ADD CONSTRAINT "ry.ods_lwzxsfsj_fee_records_01" PRIMARY KEY (big_id);


--
-- Name: ods_lwzxsfsj_fee_station_exit_01_legacy ry.ods_lwzxsfsj_fee_station_exit_01; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy
    ADD CONSTRAINT "ry.ods_lwzxsfsj_fee_station_exit_01" PRIMARY KEY (big_id);


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_legacy ry.ods_rt_szdn_snapshot_flow_addcode; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy
    ADD CONSTRAINT "ry.ods_rt_szdn_snapshot_flow_addcode" PRIMARY KEY (big_id);


--
-- Name: ods_szdn_gantry ry.ods_szdn_gantry; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_gantry
    ADD CONSTRAINT "ry.ods_szdn_gantry" PRIMARY KEY (id);


--
-- Name: ods_szdn_section ry.ods_szdn_section; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_section
    ADD CONSTRAINT "ry.ods_szdn_section" PRIMARY KEY (id);


--
-- Name: ods_szdn_toll ry.ods_szdn_toll; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_szdn_toll
    ADD CONSTRAINT "ry.ods_szdn_toll" PRIMARY KEY (id);


--
-- Name: ods_yhgl_v_base_org ry.ods_yhgl_v_base_org; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_yhgl_v_base_org
    ADD CONSTRAINT "ry.ods_yhgl_v_base_org" PRIMARY KEY (id);


--
-- Name: schema_migration_log schema_migration_log_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.schema_migration_log
    ADD CONSTRAINT schema_migration_log_pkey PRIMARY KEY (version);


--
-- Name: ods_rt_szdn_snapshot_flow_addcode_abnormal uq_addcode_abn_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_addcode_abnormal
    ADD CONSTRAINT uq_addcode_abn_key UNIQUE (platenumber, big_id, loadtime, snapshottime);


--
-- Name: zdata_trail_fitting_v1 uq_opt2_trail_fitting_cid_extime; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v1
    ADD CONSTRAINT uq_opt2_trail_fitting_cid_extime UNIQUE (cid, extime);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy uq_prov_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy
    ADD CONSTRAINT uq_prov_key UNIQUE (platenumber, big_id, loadtime, headcapturetime);


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy uq_station_addcode_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy
    ADD CONSTRAINT uq_station_addcode_key UNIQUE (platenumber, big_id, loadtime, snapshottime);


--
-- Name: zdata_trail_fitting_legacy uq_zdata_trail_fitting_cid_extime; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_legacy
    ADD CONSTRAINT uq_zdata_trail_fitting_cid_extime UNIQUE (cid, extime);


--
-- Name: zdata_location_dict zdata_location_dict_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_location_dict
    ADD CONSTRAINT zdata_location_dict_pkey PRIMARY KEY (id);


--
-- Name: zdata_trail_cid_anchor zdata_trail_cid_anchor_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_cid_anchor
    ADD CONSTRAINT zdata_trail_cid_anchor_pkey PRIMARY KEY (cid);


--
-- Name: zdata_trail_fitting_p20251001 zdata_trail_fitting_p20251001_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251001
    ADD CONSTRAINT zdata_trail_fitting_p20251001_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251001 zdata_trail_fitting_p20251001_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251001
    ADD CONSTRAINT zdata_trail_fitting_p20251001_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251002 zdata_trail_fitting_p20251002_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251002
    ADD CONSTRAINT zdata_trail_fitting_p20251002_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251002 zdata_trail_fitting_p20251002_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251002
    ADD CONSTRAINT zdata_trail_fitting_p20251002_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251003 zdata_trail_fitting_p20251003_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251003
    ADD CONSTRAINT zdata_trail_fitting_p20251003_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251003 zdata_trail_fitting_p20251003_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251003
    ADD CONSTRAINT zdata_trail_fitting_p20251003_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251004 zdata_trail_fitting_p20251004_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251004
    ADD CONSTRAINT zdata_trail_fitting_p20251004_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251004 zdata_trail_fitting_p20251004_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251004
    ADD CONSTRAINT zdata_trail_fitting_p20251004_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251005 zdata_trail_fitting_p20251005_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251005
    ADD CONSTRAINT zdata_trail_fitting_p20251005_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251005 zdata_trail_fitting_p20251005_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251005
    ADD CONSTRAINT zdata_trail_fitting_p20251005_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251006 zdata_trail_fitting_p20251006_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251006
    ADD CONSTRAINT zdata_trail_fitting_p20251006_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251006 zdata_trail_fitting_p20251006_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251006
    ADD CONSTRAINT zdata_trail_fitting_p20251006_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251007 zdata_trail_fitting_p20251007_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251007
    ADD CONSTRAINT zdata_trail_fitting_p20251007_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251007 zdata_trail_fitting_p20251007_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251007
    ADD CONSTRAINT zdata_trail_fitting_p20251007_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251008 zdata_trail_fitting_p20251008_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251008
    ADD CONSTRAINT zdata_trail_fitting_p20251008_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251008 zdata_trail_fitting_p20251008_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251008
    ADD CONSTRAINT zdata_trail_fitting_p20251008_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251009 zdata_trail_fitting_p20251009_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251009
    ADD CONSTRAINT zdata_trail_fitting_p20251009_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251009 zdata_trail_fitting_p20251009_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251009
    ADD CONSTRAINT zdata_trail_fitting_p20251009_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251010 zdata_trail_fitting_p20251010_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251010
    ADD CONSTRAINT zdata_trail_fitting_p20251010_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251010 zdata_trail_fitting_p20251010_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251010
    ADD CONSTRAINT zdata_trail_fitting_p20251010_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251011 zdata_trail_fitting_p20251011_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251011
    ADD CONSTRAINT zdata_trail_fitting_p20251011_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251011 zdata_trail_fitting_p20251011_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251011
    ADD CONSTRAINT zdata_trail_fitting_p20251011_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251012 zdata_trail_fitting_p20251012_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251012
    ADD CONSTRAINT zdata_trail_fitting_p20251012_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251012 zdata_trail_fitting_p20251012_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251012
    ADD CONSTRAINT zdata_trail_fitting_p20251012_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251013 zdata_trail_fitting_p20251013_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251013
    ADD CONSTRAINT zdata_trail_fitting_p20251013_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251013 zdata_trail_fitting_p20251013_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251013
    ADD CONSTRAINT zdata_trail_fitting_p20251013_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251014 zdata_trail_fitting_p20251014_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251014
    ADD CONSTRAINT zdata_trail_fitting_p20251014_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251014 zdata_trail_fitting_p20251014_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251014
    ADD CONSTRAINT zdata_trail_fitting_p20251014_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251015 zdata_trail_fitting_p20251015_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251015
    ADD CONSTRAINT zdata_trail_fitting_p20251015_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251015 zdata_trail_fitting_p20251015_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251015
    ADD CONSTRAINT zdata_trail_fitting_p20251015_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251016 zdata_trail_fitting_p20251016_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251016
    ADD CONSTRAINT zdata_trail_fitting_p20251016_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251016 zdata_trail_fitting_p20251016_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251016
    ADD CONSTRAINT zdata_trail_fitting_p20251016_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251017 zdata_trail_fitting_p20251017_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251017
    ADD CONSTRAINT zdata_trail_fitting_p20251017_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251017 zdata_trail_fitting_p20251017_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251017
    ADD CONSTRAINT zdata_trail_fitting_p20251017_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251018 zdata_trail_fitting_p20251018_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251018
    ADD CONSTRAINT zdata_trail_fitting_p20251018_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251018 zdata_trail_fitting_p20251018_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251018
    ADD CONSTRAINT zdata_trail_fitting_p20251018_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251019 zdata_trail_fitting_p20251019_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251019
    ADD CONSTRAINT zdata_trail_fitting_p20251019_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251019 zdata_trail_fitting_p20251019_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251019
    ADD CONSTRAINT zdata_trail_fitting_p20251019_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251020 zdata_trail_fitting_p20251020_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251020
    ADD CONSTRAINT zdata_trail_fitting_p20251020_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251020 zdata_trail_fitting_p20251020_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251020
    ADD CONSTRAINT zdata_trail_fitting_p20251020_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251021 zdata_trail_fitting_p20251021_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251021
    ADD CONSTRAINT zdata_trail_fitting_p20251021_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251021 zdata_trail_fitting_p20251021_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251021
    ADD CONSTRAINT zdata_trail_fitting_p20251021_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251022 zdata_trail_fitting_p20251022_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251022
    ADD CONSTRAINT zdata_trail_fitting_p20251022_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251022 zdata_trail_fitting_p20251022_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251022
    ADD CONSTRAINT zdata_trail_fitting_p20251022_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251023 zdata_trail_fitting_p20251023_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251023
    ADD CONSTRAINT zdata_trail_fitting_p20251023_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251023 zdata_trail_fitting_p20251023_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251023
    ADD CONSTRAINT zdata_trail_fitting_p20251023_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251024 zdata_trail_fitting_p20251024_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251024
    ADD CONSTRAINT zdata_trail_fitting_p20251024_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251024 zdata_trail_fitting_p20251024_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251024
    ADD CONSTRAINT zdata_trail_fitting_p20251024_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251025 zdata_trail_fitting_p20251025_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251025
    ADD CONSTRAINT zdata_trail_fitting_p20251025_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251025 zdata_trail_fitting_p20251025_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251025
    ADD CONSTRAINT zdata_trail_fitting_p20251025_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251026 zdata_trail_fitting_p20251026_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251026
    ADD CONSTRAINT zdata_trail_fitting_p20251026_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251026 zdata_trail_fitting_p20251026_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251026
    ADD CONSTRAINT zdata_trail_fitting_p20251026_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251027 zdata_trail_fitting_p20251027_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251027
    ADD CONSTRAINT zdata_trail_fitting_p20251027_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251027 zdata_trail_fitting_p20251027_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251027
    ADD CONSTRAINT zdata_trail_fitting_p20251027_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251028 zdata_trail_fitting_p20251028_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251028
    ADD CONSTRAINT zdata_trail_fitting_p20251028_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251028 zdata_trail_fitting_p20251028_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251028
    ADD CONSTRAINT zdata_trail_fitting_p20251028_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251029 zdata_trail_fitting_p20251029_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251029
    ADD CONSTRAINT zdata_trail_fitting_p20251029_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251029 zdata_trail_fitting_p20251029_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251029
    ADD CONSTRAINT zdata_trail_fitting_p20251029_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251030 zdata_trail_fitting_p20251030_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251030
    ADD CONSTRAINT zdata_trail_fitting_p20251030_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251030 zdata_trail_fitting_p20251030_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251030
    ADD CONSTRAINT zdata_trail_fitting_p20251030_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251031 zdata_trail_fitting_p20251031_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251031
    ADD CONSTRAINT zdata_trail_fitting_p20251031_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251031 zdata_trail_fitting_p20251031_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251031
    ADD CONSTRAINT zdata_trail_fitting_p20251031_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251101 zdata_trail_fitting_p20251101_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251101
    ADD CONSTRAINT zdata_trail_fitting_p20251101_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251101 zdata_trail_fitting_p20251101_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251101
    ADD CONSTRAINT zdata_trail_fitting_p20251101_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251102 zdata_trail_fitting_p20251102_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251102
    ADD CONSTRAINT zdata_trail_fitting_p20251102_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251102 zdata_trail_fitting_p20251102_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251102
    ADD CONSTRAINT zdata_trail_fitting_p20251102_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251103 zdata_trail_fitting_p20251103_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251103
    ADD CONSTRAINT zdata_trail_fitting_p20251103_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251103 zdata_trail_fitting_p20251103_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251103
    ADD CONSTRAINT zdata_trail_fitting_p20251103_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251104 zdata_trail_fitting_p20251104_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251104
    ADD CONSTRAINT zdata_trail_fitting_p20251104_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251104 zdata_trail_fitting_p20251104_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251104
    ADD CONSTRAINT zdata_trail_fitting_p20251104_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251105 zdata_trail_fitting_p20251105_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251105
    ADD CONSTRAINT zdata_trail_fitting_p20251105_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251105 zdata_trail_fitting_p20251105_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251105
    ADD CONSTRAINT zdata_trail_fitting_p20251105_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251106 zdata_trail_fitting_p20251106_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251106
    ADD CONSTRAINT zdata_trail_fitting_p20251106_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251106 zdata_trail_fitting_p20251106_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251106
    ADD CONSTRAINT zdata_trail_fitting_p20251106_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251107 zdata_trail_fitting_p20251107_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251107
    ADD CONSTRAINT zdata_trail_fitting_p20251107_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251107 zdata_trail_fitting_p20251107_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251107
    ADD CONSTRAINT zdata_trail_fitting_p20251107_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251108 zdata_trail_fitting_p20251108_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251108
    ADD CONSTRAINT zdata_trail_fitting_p20251108_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251108 zdata_trail_fitting_p20251108_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251108
    ADD CONSTRAINT zdata_trail_fitting_p20251108_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251109 zdata_trail_fitting_p20251109_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251109
    ADD CONSTRAINT zdata_trail_fitting_p20251109_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251109 zdata_trail_fitting_p20251109_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251109
    ADD CONSTRAINT zdata_trail_fitting_p20251109_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251110 zdata_trail_fitting_p20251110_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251110
    ADD CONSTRAINT zdata_trail_fitting_p20251110_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251110 zdata_trail_fitting_p20251110_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251110
    ADD CONSTRAINT zdata_trail_fitting_p20251110_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251111 zdata_trail_fitting_p20251111_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251111
    ADD CONSTRAINT zdata_trail_fitting_p20251111_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251111 zdata_trail_fitting_p20251111_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251111
    ADD CONSTRAINT zdata_trail_fitting_p20251111_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251112 zdata_trail_fitting_p20251112_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251112
    ADD CONSTRAINT zdata_trail_fitting_p20251112_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251112 zdata_trail_fitting_p20251112_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251112
    ADD CONSTRAINT zdata_trail_fitting_p20251112_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251113 zdata_trail_fitting_p20251113_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251113
    ADD CONSTRAINT zdata_trail_fitting_p20251113_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251113 zdata_trail_fitting_p20251113_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251113
    ADD CONSTRAINT zdata_trail_fitting_p20251113_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251114 zdata_trail_fitting_p20251114_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251114
    ADD CONSTRAINT zdata_trail_fitting_p20251114_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251114 zdata_trail_fitting_p20251114_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251114
    ADD CONSTRAINT zdata_trail_fitting_p20251114_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251115 zdata_trail_fitting_p20251115_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251115
    ADD CONSTRAINT zdata_trail_fitting_p20251115_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251115 zdata_trail_fitting_p20251115_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251115
    ADD CONSTRAINT zdata_trail_fitting_p20251115_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251116 zdata_trail_fitting_p20251116_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251116
    ADD CONSTRAINT zdata_trail_fitting_p20251116_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251116 zdata_trail_fitting_p20251116_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251116
    ADD CONSTRAINT zdata_trail_fitting_p20251116_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251117 zdata_trail_fitting_p20251117_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251117
    ADD CONSTRAINT zdata_trail_fitting_p20251117_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251117 zdata_trail_fitting_p20251117_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251117
    ADD CONSTRAINT zdata_trail_fitting_p20251117_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251118 zdata_trail_fitting_p20251118_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251118
    ADD CONSTRAINT zdata_trail_fitting_p20251118_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251118 zdata_trail_fitting_p20251118_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251118
    ADD CONSTRAINT zdata_trail_fitting_p20251118_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251119 zdata_trail_fitting_p20251119_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251119
    ADD CONSTRAINT zdata_trail_fitting_p20251119_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251119 zdata_trail_fitting_p20251119_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251119
    ADD CONSTRAINT zdata_trail_fitting_p20251119_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251120 zdata_trail_fitting_p20251120_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251120
    ADD CONSTRAINT zdata_trail_fitting_p20251120_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251120 zdata_trail_fitting_p20251120_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251120
    ADD CONSTRAINT zdata_trail_fitting_p20251120_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251121 zdata_trail_fitting_p20251121_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251121
    ADD CONSTRAINT zdata_trail_fitting_p20251121_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251121 zdata_trail_fitting_p20251121_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251121
    ADD CONSTRAINT zdata_trail_fitting_p20251121_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251122 zdata_trail_fitting_p20251122_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251122
    ADD CONSTRAINT zdata_trail_fitting_p20251122_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251122 zdata_trail_fitting_p20251122_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251122
    ADD CONSTRAINT zdata_trail_fitting_p20251122_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251123 zdata_trail_fitting_p20251123_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251123
    ADD CONSTRAINT zdata_trail_fitting_p20251123_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251123 zdata_trail_fitting_p20251123_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251123
    ADD CONSTRAINT zdata_trail_fitting_p20251123_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251124 zdata_trail_fitting_p20251124_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251124
    ADD CONSTRAINT zdata_trail_fitting_p20251124_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251124 zdata_trail_fitting_p20251124_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251124
    ADD CONSTRAINT zdata_trail_fitting_p20251124_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251125 zdata_trail_fitting_p20251125_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251125
    ADD CONSTRAINT zdata_trail_fitting_p20251125_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251125 zdata_trail_fitting_p20251125_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251125
    ADD CONSTRAINT zdata_trail_fitting_p20251125_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251126 zdata_trail_fitting_p20251126_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251126
    ADD CONSTRAINT zdata_trail_fitting_p20251126_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251126 zdata_trail_fitting_p20251126_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251126
    ADD CONSTRAINT zdata_trail_fitting_p20251126_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251127 zdata_trail_fitting_p20251127_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251127
    ADD CONSTRAINT zdata_trail_fitting_p20251127_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251127 zdata_trail_fitting_p20251127_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251127
    ADD CONSTRAINT zdata_trail_fitting_p20251127_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p20251128 zdata_trail_fitting_p20251128_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251128
    ADD CONSTRAINT zdata_trail_fitting_p20251128_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p20251128 zdata_trail_fitting_p20251128_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p20251128
    ADD CONSTRAINT zdata_trail_fitting_p20251128_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_patch zdata_trail_fitting_patch_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_patch
    ADD CONSTRAINT zdata_trail_fitting_patch_pkey PRIMARY KEY (cid, version_no, created_at);


--
-- Name: zdata_trail_fitting_patch_p202611 zdata_trail_fitting_patch_p202611_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_patch_p202611
    ADD CONSTRAINT zdata_trail_fitting_patch_p202611_pkey PRIMARY KEY (cid, version_no, created_at);


--
-- Name: zdata_trail_fitting_patch_p202612 zdata_trail_fitting_patch_p202612_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_patch_p202612
    ADD CONSTRAINT zdata_trail_fitting_patch_p202612_pkey PRIMARY KEY (cid, version_no, created_at);


--
-- Name: zdata_trail_fitting_patch_p202701 zdata_trail_fitting_patch_p202701_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_patch_p202701
    ADD CONSTRAINT zdata_trail_fitting_patch_p202701_pkey PRIMARY KEY (cid, version_no, created_at);


--
-- Name: zdata_trail_fitting_patch_pdefault zdata_trail_fitting_patch_pdefault_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_patch_pdefault
    ADD CONSTRAINT zdata_trail_fitting_patch_pdefault_pkey PRIMARY KEY (cid, version_no, created_at);


--
-- Name: zdata_trail_fitting_pdefault zdata_trail_fitting_pdefault_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_pdefault
    ADD CONSTRAINT zdata_trail_fitting_pdefault_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_pdefault zdata_trail_fitting_pdefault_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_pdefault
    ADD CONSTRAINT zdata_trail_fitting_pdefault_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting zdata_trail_fitting_v3_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting
    ADD CONSTRAINT zdata_trail_fitting_v3_pkey PRIMARY KEY (cid, entime);


--
-- Name: zdata_trail_fitting_v3_p202509 zdata_trail_fitting_v3_p202509_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v3_p202509
    ADD CONSTRAINT zdata_trail_fitting_v3_p202509_pkey PRIMARY KEY (cid, entime);


--
-- Name: zdata_trail_fitting_v3_p202510 zdata_trail_fitting_v3_p202510_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v3_p202510
    ADD CONSTRAINT zdata_trail_fitting_v3_p202510_pkey PRIMARY KEY (cid, entime);


--
-- Name: zdata_trail_fitting_v3_p202511 zdata_trail_fitting_v3_p202511_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v3_p202511
    ADD CONSTRAINT zdata_trail_fitting_v3_p202511_pkey PRIMARY KEY (cid, entime);


--
-- Name: zdata_trail_fitting_v3_p202611 zdata_trail_fitting_v3_p202611_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v3_p202611
    ADD CONSTRAINT zdata_trail_fitting_v3_p202611_pkey PRIMARY KEY (cid, entime);


--
-- Name: zdata_trail_fitting_v3_p202612 zdata_trail_fitting_v3_p202612_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v3_p202612
    ADD CONSTRAINT zdata_trail_fitting_v3_p202612_pkey PRIMARY KEY (cid, entime);


--
-- Name: zdata_trail_fitting_v3_p202701 zdata_trail_fitting_v3_p202701_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v3_p202701
    ADD CONSTRAINT zdata_trail_fitting_v3_p202701_pkey PRIMARY KEY (cid, entime);


--
-- Name: zdata_trail_fitting_v3_pdefault zdata_trail_fitting_v3_pdefault_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_v3_pdefault
    ADD CONSTRAINT zdata_trail_fitting_v3_pdefault_pkey PRIMARY KEY (cid, entime);


--
-- Name: zdata_trail_unfitting zdata_trail_unfitting_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_unfitting
    ADD CONSTRAINT zdata_trail_unfitting_pkey PRIMARY KEY (capturedate, platenumber);


--
-- Name: idx_export_status; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_export_status ON ctl.export_task USING btree (status, created_at);


--
-- Name: idx_export_user; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_export_user ON ctl.export_task USING btree (user_id, created_at DESC);


--
-- Name: idx_gap_topic; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_gap_topic ON ctl.pre_bronze_gap USING btree (topic, partition_id, gap_from_offset);


--
-- Name: idx_image_event; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_image_event ON ctl.image_catalog USING btree (event_id);


--
-- Name: idx_image_facility; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_image_facility ON ctl.image_catalog USING btree (facility_id, capture_time DESC);


--
-- Name: idx_image_retention; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_image_retention ON ctl.image_catalog USING btree (retention_class, capture_time);


--
-- Name: idx_image_sha; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_image_sha ON ctl.image_catalog USING btree (sha256);


--
-- Name: idx_ingest_audit_dedupe; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_ingest_audit_dedupe ON ctl.ingest_audit USING btree (dedupe_key, detected_at);


--
-- Name: idx_ingest_audit_event; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_ingest_audit_event ON ctl.ingest_audit USING btree (event_id);


--
-- Name: idx_revision_cid; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_revision_cid ON ctl.trail_revision USING btree (cid, occurred_at);


--
-- Name: idx_revision_event; Type: INDEX; Schema: ctl; Owner: -
--

CREATE INDEX idx_revision_event ON ctl.trail_revision USING btree (event_id, occurred_at);


--
-- Name: ix_opt2_flow_cxzt_plate_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_cxzt_plate_time ON jl_data01.ods_cxzt_fwqclls USING btree (plate, crosstime);


--
-- Name: ix_opt2_flow_cxzt_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_cxzt_time ON jl_data01.ods_cxzt_fwqclls USING btree (crosstime);


--
-- Name: ix_opt2_flow_enter_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_enter_time ON jl_data01.ods_lwzxsfsj_fee_station_enter_01 USING btree (entime);


--
-- Name: ix_opt2_flow_exit_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_exit_time ON jl_data01.ods_lwzxsfsj_fee_station_exit_01 USING btree (extime);


--
-- Name: ix_opt2_flow_fee_plate_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_fee_plate_time ON jl_data01.ods_lwzxsfsj_fee_records_01 USING btree (plate, transtime);


--
-- Name: ix_opt2_flow_fee_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_fee_time ON jl_data01.ods_lwzxsfsj_fee_records_01 USING btree (transtime);


--
-- Name: ix_opt2_flow_gantry_plate_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_gantry_plate_time ON jl_data01.ods_rt_szdn_snapshot_flow_addcode USING btree (plate, snapshottime);


--
-- Name: ix_opt2_flow_gantry_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_gantry_time ON jl_data01.ods_rt_szdn_snapshot_flow_addcode USING brin (snapshottime) WITH (pages_per_range='32');


--
-- Name: ix_opt2_flow_prov_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_prov_time ON jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode USING btree (headcapturetime);


--
-- Name: ix_opt2_flow_station_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_station_time ON jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode USING btree (snapshottime);


--
-- Name: ix_opt2_flow_weight_plate_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_weight_plate_time ON jl_data01.ods_szdn_province_border_vehicle_weight_newstructure USING btree (plate, check_time);


--
-- Name: ix_opt2_flow_weight_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_flow_weight_time ON jl_data01.ods_szdn_province_border_vehicle_weight_newstructure USING btree (check_time);


--
-- Name: ix_opt2_id_map_new; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_id_map_new ON jl_data01.opt2_id_map USING btree (table_name, new_big_id);


--
-- Name: ix_opt2_raw_archive_plate_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_raw_archive_plate_time ON jl_data01.ods_raw_event_archive USING btree (plate_raw, capture_time);


--
-- Name: ix_opt2_raw_archive_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_raw_archive_time ON jl_data01.ods_raw_event_archive USING btree (capture_time);


--
-- Name: ix_opt2_sync_outbox_pending; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_sync_outbox_pending ON jl_data01.search_sync_outbox USING btree (id) WHERE (status = 0);


--
-- Name: ix_opt2_trail_fitting_cid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_trail_fitting_cid ON ONLY jl_data01.zdata_trail_fitting_v1 USING btree (cid);


--
-- Name: ix_opt2_trail_fitting_plate_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_trail_fitting_plate_time ON ONLY jl_data01.zdata_trail_fitting_v1 USING btree (plate, extime);


--
-- Name: ix_opt2_trail_fitting_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_trail_fitting_time ON ONLY jl_data01.zdata_trail_fitting_v1 USING btree (extime);


--
-- Name: ix_trail_v3_cid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_trail_v3_cid ON ONLY jl_data01.zdata_trail_fitting USING btree (cid);


--
-- Name: ix_trail_v3_extime; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_trail_v3_extime ON ONLY jl_data01.zdata_trail_fitting USING btree (extime);


--
-- Name: ix_trail_v3_plate_extime; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_trail_v3_plate_extime ON ONLY jl_data01.zdata_trail_fitting USING btree (plate, extime);


--
-- Name: uq_opt2_code_map_code; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_code_map_code ON jl_data01.opt2_code_map USING btree (domain, code);


--
-- Name: uq_opt2_flow_cxzt_datauuid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_flow_cxzt_datauuid ON jl_data01.ods_cxzt_fwqclls USING btree (datauuid);


--
-- Name: uq_opt2_flow_enter_cid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_flow_enter_cid ON jl_data01.ods_lwzxsfsj_fee_station_enter_01 USING btree (cid) WHERE (cid IS NOT NULL);


--
-- Name: uq_opt2_flow_exit_cid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_flow_exit_cid ON jl_data01.ods_lwzxsfsj_fee_station_exit_01 USING btree (cid) WHERE (cid IS NOT NULL);


--
-- Name: uq_opt2_flow_fee_cid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_flow_fee_cid ON jl_data01.ods_lwzxsfsj_fee_records_01 USING btree (cid) WHERE (cid IS NOT NULL);


--
-- Name: uq_opt2_flow_gantry_datauuid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_flow_gantry_datauuid ON jl_data01.ods_rt_szdn_snapshot_flow_addcode USING btree (datauuid);


--
-- Name: uq_opt2_flow_prov_datauuid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_flow_prov_datauuid ON jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode USING btree (datauuid);


--
-- Name: uq_opt2_flow_service_datauuid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_flow_service_datauuid ON jl_data01.ods_cxzt_fwqclls USING btree (datauuid) WHERE (datauuid IS NOT NULL);


--
-- Name: uq_opt2_flow_station_datauuid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_flow_station_datauuid ON jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode USING btree (datauuid);


--
-- Name: uq_opt2_flow_weight_datauuid; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_flow_weight_datauuid ON jl_data01.ods_szdn_province_border_vehicle_weight_newstructure USING btree (datauuid);


--
-- Name: uq_opt2_id_alloc_new; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_id_alloc_new ON jl_data01.opt2_id_alloc USING btree (table_name, new_big_id);


--
-- Name: uq_opt2_raw_archive_event_id; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_raw_archive_event_id ON jl_data01.ods_raw_event_archive USING btree (event_id);


--
-- Name: uq_opt2_sync_outbox_event_id; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE UNIQUE INDEX uq_opt2_sync_outbox_event_id ON jl_data01.search_sync_outbox USING btree (event_id);


--
-- Name: zdata_trail_fitting_p20251001_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251001_cid_idx ON jl_data01.zdata_trail_fitting_p20251001 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251001_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251001_extime_idx ON jl_data01.zdata_trail_fitting_p20251001 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251001_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251001_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251001 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251002_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251002_cid_idx ON jl_data01.zdata_trail_fitting_p20251002 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251002_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251002_extime_idx ON jl_data01.zdata_trail_fitting_p20251002 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251002_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251002_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251002 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251003_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251003_cid_idx ON jl_data01.zdata_trail_fitting_p20251003 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251003_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251003_extime_idx ON jl_data01.zdata_trail_fitting_p20251003 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251003_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251003_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251003 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251004_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251004_cid_idx ON jl_data01.zdata_trail_fitting_p20251004 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251004_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251004_extime_idx ON jl_data01.zdata_trail_fitting_p20251004 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251004_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251004_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251004 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251005_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251005_cid_idx ON jl_data01.zdata_trail_fitting_p20251005 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251005_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251005_extime_idx ON jl_data01.zdata_trail_fitting_p20251005 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251005_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251005_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251005 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251006_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251006_cid_idx ON jl_data01.zdata_trail_fitting_p20251006 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251006_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251006_extime_idx ON jl_data01.zdata_trail_fitting_p20251006 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251006_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251006_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251006 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251007_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251007_cid_idx ON jl_data01.zdata_trail_fitting_p20251007 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251007_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251007_extime_idx ON jl_data01.zdata_trail_fitting_p20251007 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251007_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251007_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251007 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251008_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251008_cid_idx ON jl_data01.zdata_trail_fitting_p20251008 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251008_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251008_extime_idx ON jl_data01.zdata_trail_fitting_p20251008 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251008_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251008_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251008 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251009_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251009_cid_idx ON jl_data01.zdata_trail_fitting_p20251009 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251009_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251009_extime_idx ON jl_data01.zdata_trail_fitting_p20251009 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251009_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251009_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251009 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251010_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251010_cid_idx ON jl_data01.zdata_trail_fitting_p20251010 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251010_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251010_extime_idx ON jl_data01.zdata_trail_fitting_p20251010 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251010_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251010_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251010 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251011_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251011_cid_idx ON jl_data01.zdata_trail_fitting_p20251011 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251011_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251011_extime_idx ON jl_data01.zdata_trail_fitting_p20251011 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251011_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251011_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251011 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251012_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251012_cid_idx ON jl_data01.zdata_trail_fitting_p20251012 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251012_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251012_extime_idx ON jl_data01.zdata_trail_fitting_p20251012 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251012_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251012_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251012 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251013_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251013_cid_idx ON jl_data01.zdata_trail_fitting_p20251013 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251013_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251013_extime_idx ON jl_data01.zdata_trail_fitting_p20251013 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251013_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251013_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251013 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251014_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251014_cid_idx ON jl_data01.zdata_trail_fitting_p20251014 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251014_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251014_extime_idx ON jl_data01.zdata_trail_fitting_p20251014 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251014_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251014_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251014 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251015_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251015_cid_idx ON jl_data01.zdata_trail_fitting_p20251015 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251015_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251015_extime_idx ON jl_data01.zdata_trail_fitting_p20251015 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251015_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251015_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251015 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251016_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251016_cid_idx ON jl_data01.zdata_trail_fitting_p20251016 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251016_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251016_extime_idx ON jl_data01.zdata_trail_fitting_p20251016 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251016_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251016_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251016 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251017_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251017_cid_idx ON jl_data01.zdata_trail_fitting_p20251017 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251017_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251017_extime_idx ON jl_data01.zdata_trail_fitting_p20251017 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251017_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251017_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251017 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251018_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251018_cid_idx ON jl_data01.zdata_trail_fitting_p20251018 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251018_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251018_extime_idx ON jl_data01.zdata_trail_fitting_p20251018 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251018_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251018_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251018 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251019_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251019_cid_idx ON jl_data01.zdata_trail_fitting_p20251019 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251019_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251019_extime_idx ON jl_data01.zdata_trail_fitting_p20251019 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251019_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251019_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251019 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251020_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251020_cid_idx ON jl_data01.zdata_trail_fitting_p20251020 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251020_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251020_extime_idx ON jl_data01.zdata_trail_fitting_p20251020 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251020_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251020_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251020 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251021_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251021_cid_idx ON jl_data01.zdata_trail_fitting_p20251021 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251021_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251021_extime_idx ON jl_data01.zdata_trail_fitting_p20251021 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251021_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251021_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251021 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251022_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251022_cid_idx ON jl_data01.zdata_trail_fitting_p20251022 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251022_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251022_extime_idx ON jl_data01.zdata_trail_fitting_p20251022 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251022_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251022_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251022 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251023_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251023_cid_idx ON jl_data01.zdata_trail_fitting_p20251023 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251023_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251023_extime_idx ON jl_data01.zdata_trail_fitting_p20251023 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251023_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251023_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251023 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251024_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251024_cid_idx ON jl_data01.zdata_trail_fitting_p20251024 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251024_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251024_extime_idx ON jl_data01.zdata_trail_fitting_p20251024 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251024_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251024_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251024 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251025_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251025_cid_idx ON jl_data01.zdata_trail_fitting_p20251025 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251025_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251025_extime_idx ON jl_data01.zdata_trail_fitting_p20251025 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251025_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251025_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251025 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251026_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251026_cid_idx ON jl_data01.zdata_trail_fitting_p20251026 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251026_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251026_extime_idx ON jl_data01.zdata_trail_fitting_p20251026 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251026_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251026_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251026 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251027_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251027_cid_idx ON jl_data01.zdata_trail_fitting_p20251027 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251027_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251027_extime_idx ON jl_data01.zdata_trail_fitting_p20251027 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251027_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251027_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251027 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251028_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251028_cid_idx ON jl_data01.zdata_trail_fitting_p20251028 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251028_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251028_extime_idx ON jl_data01.zdata_trail_fitting_p20251028 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251028_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251028_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251028 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251029_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251029_cid_idx ON jl_data01.zdata_trail_fitting_p20251029 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251029_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251029_extime_idx ON jl_data01.zdata_trail_fitting_p20251029 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251029_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251029_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251029 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251030_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251030_cid_idx ON jl_data01.zdata_trail_fitting_p20251030 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251030_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251030_extime_idx ON jl_data01.zdata_trail_fitting_p20251030 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251030_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251030_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251030 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251031_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251031_cid_idx ON jl_data01.zdata_trail_fitting_p20251031 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251031_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251031_extime_idx ON jl_data01.zdata_trail_fitting_p20251031 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251031_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251031_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251031 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251101_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251101_cid_idx ON jl_data01.zdata_trail_fitting_p20251101 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251101_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251101_extime_idx ON jl_data01.zdata_trail_fitting_p20251101 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251101_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251101_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251101 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251102_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251102_cid_idx ON jl_data01.zdata_trail_fitting_p20251102 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251102_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251102_extime_idx ON jl_data01.zdata_trail_fitting_p20251102 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251102_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251102_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251102 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251103_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251103_cid_idx ON jl_data01.zdata_trail_fitting_p20251103 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251103_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251103_extime_idx ON jl_data01.zdata_trail_fitting_p20251103 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251103_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251103_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251103 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251104_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251104_cid_idx ON jl_data01.zdata_trail_fitting_p20251104 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251104_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251104_extime_idx ON jl_data01.zdata_trail_fitting_p20251104 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251104_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251104_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251104 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251105_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251105_cid_idx ON jl_data01.zdata_trail_fitting_p20251105 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251105_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251105_extime_idx ON jl_data01.zdata_trail_fitting_p20251105 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251105_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251105_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251105 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251106_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251106_cid_idx ON jl_data01.zdata_trail_fitting_p20251106 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251106_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251106_extime_idx ON jl_data01.zdata_trail_fitting_p20251106 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251106_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251106_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251106 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251107_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251107_cid_idx ON jl_data01.zdata_trail_fitting_p20251107 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251107_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251107_extime_idx ON jl_data01.zdata_trail_fitting_p20251107 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251107_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251107_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251107 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251108_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251108_cid_idx ON jl_data01.zdata_trail_fitting_p20251108 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251108_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251108_extime_idx ON jl_data01.zdata_trail_fitting_p20251108 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251108_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251108_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251108 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251109_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251109_cid_idx ON jl_data01.zdata_trail_fitting_p20251109 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251109_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251109_extime_idx ON jl_data01.zdata_trail_fitting_p20251109 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251109_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251109_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251109 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251110_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251110_cid_idx ON jl_data01.zdata_trail_fitting_p20251110 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251110_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251110_extime_idx ON jl_data01.zdata_trail_fitting_p20251110 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251110_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251110_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251110 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251111_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251111_cid_idx ON jl_data01.zdata_trail_fitting_p20251111 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251111_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251111_extime_idx ON jl_data01.zdata_trail_fitting_p20251111 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251111_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251111_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251111 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251112_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251112_cid_idx ON jl_data01.zdata_trail_fitting_p20251112 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251112_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251112_extime_idx ON jl_data01.zdata_trail_fitting_p20251112 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251112_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251112_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251112 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251113_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251113_cid_idx ON jl_data01.zdata_trail_fitting_p20251113 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251113_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251113_extime_idx ON jl_data01.zdata_trail_fitting_p20251113 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251113_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251113_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251113 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251114_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251114_cid_idx ON jl_data01.zdata_trail_fitting_p20251114 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251114_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251114_extime_idx ON jl_data01.zdata_trail_fitting_p20251114 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251114_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251114_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251114 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251115_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251115_cid_idx ON jl_data01.zdata_trail_fitting_p20251115 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251115_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251115_extime_idx ON jl_data01.zdata_trail_fitting_p20251115 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251115_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251115_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251115 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251116_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251116_cid_idx ON jl_data01.zdata_trail_fitting_p20251116 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251116_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251116_extime_idx ON jl_data01.zdata_trail_fitting_p20251116 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251116_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251116_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251116 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251117_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251117_cid_idx ON jl_data01.zdata_trail_fitting_p20251117 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251117_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251117_extime_idx ON jl_data01.zdata_trail_fitting_p20251117 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251117_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251117_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251117 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251118_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251118_cid_idx ON jl_data01.zdata_trail_fitting_p20251118 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251118_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251118_extime_idx ON jl_data01.zdata_trail_fitting_p20251118 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251118_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251118_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251118 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251119_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251119_cid_idx ON jl_data01.zdata_trail_fitting_p20251119 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251119_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251119_extime_idx ON jl_data01.zdata_trail_fitting_p20251119 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251119_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251119_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251119 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251120_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251120_cid_idx ON jl_data01.zdata_trail_fitting_p20251120 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251120_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251120_extime_idx ON jl_data01.zdata_trail_fitting_p20251120 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251120_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251120_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251120 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251121_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251121_cid_idx ON jl_data01.zdata_trail_fitting_p20251121 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251121_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251121_extime_idx ON jl_data01.zdata_trail_fitting_p20251121 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251121_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251121_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251121 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251122_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251122_cid_idx ON jl_data01.zdata_trail_fitting_p20251122 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251122_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251122_extime_idx ON jl_data01.zdata_trail_fitting_p20251122 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251122_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251122_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251122 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251123_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251123_cid_idx ON jl_data01.zdata_trail_fitting_p20251123 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251123_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251123_extime_idx ON jl_data01.zdata_trail_fitting_p20251123 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251123_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251123_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251123 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251124_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251124_cid_idx ON jl_data01.zdata_trail_fitting_p20251124 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251124_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251124_extime_idx ON jl_data01.zdata_trail_fitting_p20251124 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251124_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251124_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251124 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251125_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251125_cid_idx ON jl_data01.zdata_trail_fitting_p20251125 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251125_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251125_extime_idx ON jl_data01.zdata_trail_fitting_p20251125 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251125_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251125_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251125 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251126_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251126_cid_idx ON jl_data01.zdata_trail_fitting_p20251126 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251126_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251126_extime_idx ON jl_data01.zdata_trail_fitting_p20251126 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251126_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251126_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251126 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251127_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251127_cid_idx ON jl_data01.zdata_trail_fitting_p20251127 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251127_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251127_extime_idx ON jl_data01.zdata_trail_fitting_p20251127 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251127_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251127_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251127 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251128_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251128_cid_idx ON jl_data01.zdata_trail_fitting_p20251128 USING btree (cid);


--
-- Name: zdata_trail_fitting_p20251128_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251128_extime_idx ON jl_data01.zdata_trail_fitting_p20251128 USING btree (extime);


--
-- Name: zdata_trail_fitting_p20251128_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p20251128_plate_extime_idx ON jl_data01.zdata_trail_fitting_p20251128 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_pdefault_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_pdefault_cid_idx ON jl_data01.zdata_trail_fitting_pdefault USING btree (cid);


--
-- Name: zdata_trail_fitting_pdefault_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_pdefault_extime_idx ON jl_data01.zdata_trail_fitting_pdefault USING btree (extime);


--
-- Name: zdata_trail_fitting_pdefault_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_pdefault_plate_extime_idx ON jl_data01.zdata_trail_fitting_pdefault USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_v3_p202509_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202509_cid_idx ON jl_data01.zdata_trail_fitting_v3_p202509 USING btree (cid);


--
-- Name: zdata_trail_fitting_v3_p202509_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202509_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202509 USING btree (extime);


--
-- Name: zdata_trail_fitting_v3_p202509_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202509_plate_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202509 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_v3_p202510_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202510_cid_idx ON jl_data01.zdata_trail_fitting_v3_p202510 USING btree (cid);


--
-- Name: zdata_trail_fitting_v3_p202510_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202510_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202510 USING btree (extime);


--
-- Name: zdata_trail_fitting_v3_p202510_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202510_plate_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202510 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_v3_p202511_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202511_cid_idx ON jl_data01.zdata_trail_fitting_v3_p202511 USING btree (cid);


--
-- Name: zdata_trail_fitting_v3_p202511_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202511_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202511 USING btree (extime);


--
-- Name: zdata_trail_fitting_v3_p202511_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202511_plate_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202511 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_v3_p202611_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202611_cid_idx ON jl_data01.zdata_trail_fitting_v3_p202611 USING btree (cid);


--
-- Name: zdata_trail_fitting_v3_p202611_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202611_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202611 USING btree (extime);


--
-- Name: zdata_trail_fitting_v3_p202611_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202611_plate_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202611 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_v3_p202612_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202612_cid_idx ON jl_data01.zdata_trail_fitting_v3_p202612 USING btree (cid);


--
-- Name: zdata_trail_fitting_v3_p202612_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202612_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202612 USING btree (extime);


--
-- Name: zdata_trail_fitting_v3_p202612_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202612_plate_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202612 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_v3_p202701_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202701_cid_idx ON jl_data01.zdata_trail_fitting_v3_p202701 USING btree (cid);


--
-- Name: zdata_trail_fitting_v3_p202701_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202701_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202701 USING btree (extime);


--
-- Name: zdata_trail_fitting_v3_p202701_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_p202701_plate_extime_idx ON jl_data01.zdata_trail_fitting_v3_p202701 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_v3_pdefault_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_pdefault_cid_idx ON jl_data01.zdata_trail_fitting_v3_pdefault USING btree (cid);


--
-- Name: zdata_trail_fitting_v3_pdefault_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_pdefault_extime_idx ON jl_data01.zdata_trail_fitting_v3_pdefault USING btree (extime);


--
-- Name: zdata_trail_fitting_v3_pdefault_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_v3_pdefault_plate_extime_idx ON jl_data01.zdata_trail_fitting_v3_pdefault USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p20251001_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251001_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251001_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251001_cid_idx;


--
-- Name: zdata_trail_fitting_p20251001_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251001_extime_idx;


--
-- Name: zdata_trail_fitting_p20251001_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251001_pkey;


--
-- Name: zdata_trail_fitting_p20251001_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251001_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251002_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251002_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251002_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251002_cid_idx;


--
-- Name: zdata_trail_fitting_p20251002_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251002_extime_idx;


--
-- Name: zdata_trail_fitting_p20251002_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251002_pkey;


--
-- Name: zdata_trail_fitting_p20251002_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251002_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251003_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251003_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251003_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251003_cid_idx;


--
-- Name: zdata_trail_fitting_p20251003_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251003_extime_idx;


--
-- Name: zdata_trail_fitting_p20251003_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251003_pkey;


--
-- Name: zdata_trail_fitting_p20251003_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251003_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251004_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251004_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251004_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251004_cid_idx;


--
-- Name: zdata_trail_fitting_p20251004_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251004_extime_idx;


--
-- Name: zdata_trail_fitting_p20251004_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251004_pkey;


--
-- Name: zdata_trail_fitting_p20251004_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251004_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251005_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251005_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251005_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251005_cid_idx;


--
-- Name: zdata_trail_fitting_p20251005_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251005_extime_idx;


--
-- Name: zdata_trail_fitting_p20251005_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251005_pkey;


--
-- Name: zdata_trail_fitting_p20251005_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251005_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251006_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251006_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251006_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251006_cid_idx;


--
-- Name: zdata_trail_fitting_p20251006_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251006_extime_idx;


--
-- Name: zdata_trail_fitting_p20251006_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251006_pkey;


--
-- Name: zdata_trail_fitting_p20251006_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251006_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251007_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251007_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251007_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251007_cid_idx;


--
-- Name: zdata_trail_fitting_p20251007_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251007_extime_idx;


--
-- Name: zdata_trail_fitting_p20251007_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251007_pkey;


--
-- Name: zdata_trail_fitting_p20251007_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251007_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251008_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251008_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251008_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251008_cid_idx;


--
-- Name: zdata_trail_fitting_p20251008_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251008_extime_idx;


--
-- Name: zdata_trail_fitting_p20251008_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251008_pkey;


--
-- Name: zdata_trail_fitting_p20251008_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251008_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251009_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251009_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251009_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251009_cid_idx;


--
-- Name: zdata_trail_fitting_p20251009_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251009_extime_idx;


--
-- Name: zdata_trail_fitting_p20251009_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251009_pkey;


--
-- Name: zdata_trail_fitting_p20251009_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251009_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251010_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251010_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251010_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251010_cid_idx;


--
-- Name: zdata_trail_fitting_p20251010_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251010_extime_idx;


--
-- Name: zdata_trail_fitting_p20251010_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251010_pkey;


--
-- Name: zdata_trail_fitting_p20251010_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251010_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251011_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251011_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251011_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251011_cid_idx;


--
-- Name: zdata_trail_fitting_p20251011_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251011_extime_idx;


--
-- Name: zdata_trail_fitting_p20251011_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251011_pkey;


--
-- Name: zdata_trail_fitting_p20251011_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251011_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251012_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251012_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251012_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251012_cid_idx;


--
-- Name: zdata_trail_fitting_p20251012_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251012_extime_idx;


--
-- Name: zdata_trail_fitting_p20251012_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251012_pkey;


--
-- Name: zdata_trail_fitting_p20251012_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251012_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251013_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251013_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251013_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251013_cid_idx;


--
-- Name: zdata_trail_fitting_p20251013_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251013_extime_idx;


--
-- Name: zdata_trail_fitting_p20251013_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251013_pkey;


--
-- Name: zdata_trail_fitting_p20251013_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251013_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251014_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251014_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251014_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251014_cid_idx;


--
-- Name: zdata_trail_fitting_p20251014_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251014_extime_idx;


--
-- Name: zdata_trail_fitting_p20251014_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251014_pkey;


--
-- Name: zdata_trail_fitting_p20251014_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251014_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251015_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251015_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251015_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251015_cid_idx;


--
-- Name: zdata_trail_fitting_p20251015_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251015_extime_idx;


--
-- Name: zdata_trail_fitting_p20251015_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251015_pkey;


--
-- Name: zdata_trail_fitting_p20251015_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251015_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251016_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251016_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251016_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251016_cid_idx;


--
-- Name: zdata_trail_fitting_p20251016_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251016_extime_idx;


--
-- Name: zdata_trail_fitting_p20251016_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251016_pkey;


--
-- Name: zdata_trail_fitting_p20251016_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251016_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251017_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251017_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251017_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251017_cid_idx;


--
-- Name: zdata_trail_fitting_p20251017_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251017_extime_idx;


--
-- Name: zdata_trail_fitting_p20251017_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251017_pkey;


--
-- Name: zdata_trail_fitting_p20251017_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251017_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251018_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251018_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251018_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251018_cid_idx;


--
-- Name: zdata_trail_fitting_p20251018_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251018_extime_idx;


--
-- Name: zdata_trail_fitting_p20251018_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251018_pkey;


--
-- Name: zdata_trail_fitting_p20251018_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251018_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251019_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251019_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251019_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251019_cid_idx;


--
-- Name: zdata_trail_fitting_p20251019_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251019_extime_idx;


--
-- Name: zdata_trail_fitting_p20251019_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251019_pkey;


--
-- Name: zdata_trail_fitting_p20251019_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251019_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251020_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251020_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251020_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251020_cid_idx;


--
-- Name: zdata_trail_fitting_p20251020_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251020_extime_idx;


--
-- Name: zdata_trail_fitting_p20251020_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251020_pkey;


--
-- Name: zdata_trail_fitting_p20251020_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251020_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251021_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251021_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251021_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251021_cid_idx;


--
-- Name: zdata_trail_fitting_p20251021_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251021_extime_idx;


--
-- Name: zdata_trail_fitting_p20251021_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251021_pkey;


--
-- Name: zdata_trail_fitting_p20251021_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251021_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251022_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251022_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251022_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251022_cid_idx;


--
-- Name: zdata_trail_fitting_p20251022_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251022_extime_idx;


--
-- Name: zdata_trail_fitting_p20251022_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251022_pkey;


--
-- Name: zdata_trail_fitting_p20251022_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251022_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251023_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251023_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251023_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251023_cid_idx;


--
-- Name: zdata_trail_fitting_p20251023_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251023_extime_idx;


--
-- Name: zdata_trail_fitting_p20251023_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251023_pkey;


--
-- Name: zdata_trail_fitting_p20251023_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251023_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251024_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251024_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251024_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251024_cid_idx;


--
-- Name: zdata_trail_fitting_p20251024_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251024_extime_idx;


--
-- Name: zdata_trail_fitting_p20251024_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251024_pkey;


--
-- Name: zdata_trail_fitting_p20251024_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251024_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251025_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251025_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251025_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251025_cid_idx;


--
-- Name: zdata_trail_fitting_p20251025_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251025_extime_idx;


--
-- Name: zdata_trail_fitting_p20251025_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251025_pkey;


--
-- Name: zdata_trail_fitting_p20251025_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251025_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251026_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251026_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251026_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251026_cid_idx;


--
-- Name: zdata_trail_fitting_p20251026_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251026_extime_idx;


--
-- Name: zdata_trail_fitting_p20251026_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251026_pkey;


--
-- Name: zdata_trail_fitting_p20251026_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251026_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251027_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251027_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251027_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251027_cid_idx;


--
-- Name: zdata_trail_fitting_p20251027_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251027_extime_idx;


--
-- Name: zdata_trail_fitting_p20251027_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251027_pkey;


--
-- Name: zdata_trail_fitting_p20251027_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251027_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251028_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251028_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251028_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251028_cid_idx;


--
-- Name: zdata_trail_fitting_p20251028_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251028_extime_idx;


--
-- Name: zdata_trail_fitting_p20251028_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251028_pkey;


--
-- Name: zdata_trail_fitting_p20251028_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251028_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251029_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251029_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251029_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251029_cid_idx;


--
-- Name: zdata_trail_fitting_p20251029_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251029_extime_idx;


--
-- Name: zdata_trail_fitting_p20251029_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251029_pkey;


--
-- Name: zdata_trail_fitting_p20251029_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251029_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251030_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251030_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251030_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251030_cid_idx;


--
-- Name: zdata_trail_fitting_p20251030_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251030_extime_idx;


--
-- Name: zdata_trail_fitting_p20251030_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251030_pkey;


--
-- Name: zdata_trail_fitting_p20251030_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251030_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251031_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251031_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251031_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251031_cid_idx;


--
-- Name: zdata_trail_fitting_p20251031_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251031_extime_idx;


--
-- Name: zdata_trail_fitting_p20251031_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251031_pkey;


--
-- Name: zdata_trail_fitting_p20251031_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251031_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251101_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251101_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251101_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251101_cid_idx;


--
-- Name: zdata_trail_fitting_p20251101_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251101_extime_idx;


--
-- Name: zdata_trail_fitting_p20251101_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251101_pkey;


--
-- Name: zdata_trail_fitting_p20251101_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251101_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251102_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251102_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251102_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251102_cid_idx;


--
-- Name: zdata_trail_fitting_p20251102_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251102_extime_idx;


--
-- Name: zdata_trail_fitting_p20251102_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251102_pkey;


--
-- Name: zdata_trail_fitting_p20251102_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251102_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251103_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251103_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251103_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251103_cid_idx;


--
-- Name: zdata_trail_fitting_p20251103_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251103_extime_idx;


--
-- Name: zdata_trail_fitting_p20251103_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251103_pkey;


--
-- Name: zdata_trail_fitting_p20251103_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251103_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251104_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251104_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251104_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251104_cid_idx;


--
-- Name: zdata_trail_fitting_p20251104_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251104_extime_idx;


--
-- Name: zdata_trail_fitting_p20251104_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251104_pkey;


--
-- Name: zdata_trail_fitting_p20251104_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251104_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251105_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251105_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251105_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251105_cid_idx;


--
-- Name: zdata_trail_fitting_p20251105_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251105_extime_idx;


--
-- Name: zdata_trail_fitting_p20251105_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251105_pkey;


--
-- Name: zdata_trail_fitting_p20251105_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251105_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251106_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251106_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251106_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251106_cid_idx;


--
-- Name: zdata_trail_fitting_p20251106_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251106_extime_idx;


--
-- Name: zdata_trail_fitting_p20251106_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251106_pkey;


--
-- Name: zdata_trail_fitting_p20251106_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251106_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251107_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251107_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251107_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251107_cid_idx;


--
-- Name: zdata_trail_fitting_p20251107_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251107_extime_idx;


--
-- Name: zdata_trail_fitting_p20251107_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251107_pkey;


--
-- Name: zdata_trail_fitting_p20251107_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251107_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251108_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251108_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251108_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251108_cid_idx;


--
-- Name: zdata_trail_fitting_p20251108_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251108_extime_idx;


--
-- Name: zdata_trail_fitting_p20251108_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251108_pkey;


--
-- Name: zdata_trail_fitting_p20251108_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251108_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251109_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251109_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251109_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251109_cid_idx;


--
-- Name: zdata_trail_fitting_p20251109_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251109_extime_idx;


--
-- Name: zdata_trail_fitting_p20251109_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251109_pkey;


--
-- Name: zdata_trail_fitting_p20251109_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251109_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251110_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251110_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251110_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251110_cid_idx;


--
-- Name: zdata_trail_fitting_p20251110_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251110_extime_idx;


--
-- Name: zdata_trail_fitting_p20251110_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251110_pkey;


--
-- Name: zdata_trail_fitting_p20251110_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251110_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251111_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251111_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251111_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251111_cid_idx;


--
-- Name: zdata_trail_fitting_p20251111_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251111_extime_idx;


--
-- Name: zdata_trail_fitting_p20251111_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251111_pkey;


--
-- Name: zdata_trail_fitting_p20251111_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251111_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251112_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251112_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251112_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251112_cid_idx;


--
-- Name: zdata_trail_fitting_p20251112_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251112_extime_idx;


--
-- Name: zdata_trail_fitting_p20251112_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251112_pkey;


--
-- Name: zdata_trail_fitting_p20251112_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251112_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251113_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251113_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251113_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251113_cid_idx;


--
-- Name: zdata_trail_fitting_p20251113_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251113_extime_idx;


--
-- Name: zdata_trail_fitting_p20251113_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251113_pkey;


--
-- Name: zdata_trail_fitting_p20251113_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251113_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251114_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251114_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251114_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251114_cid_idx;


--
-- Name: zdata_trail_fitting_p20251114_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251114_extime_idx;


--
-- Name: zdata_trail_fitting_p20251114_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251114_pkey;


--
-- Name: zdata_trail_fitting_p20251114_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251114_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251115_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251115_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251115_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251115_cid_idx;


--
-- Name: zdata_trail_fitting_p20251115_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251115_extime_idx;


--
-- Name: zdata_trail_fitting_p20251115_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251115_pkey;


--
-- Name: zdata_trail_fitting_p20251115_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251115_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251116_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251116_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251116_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251116_cid_idx;


--
-- Name: zdata_trail_fitting_p20251116_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251116_extime_idx;


--
-- Name: zdata_trail_fitting_p20251116_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251116_pkey;


--
-- Name: zdata_trail_fitting_p20251116_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251116_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251117_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251117_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251117_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251117_cid_idx;


--
-- Name: zdata_trail_fitting_p20251117_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251117_extime_idx;


--
-- Name: zdata_trail_fitting_p20251117_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251117_pkey;


--
-- Name: zdata_trail_fitting_p20251117_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251117_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251118_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251118_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251118_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251118_cid_idx;


--
-- Name: zdata_trail_fitting_p20251118_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251118_extime_idx;


--
-- Name: zdata_trail_fitting_p20251118_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251118_pkey;


--
-- Name: zdata_trail_fitting_p20251118_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251118_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251119_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251119_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251119_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251119_cid_idx;


--
-- Name: zdata_trail_fitting_p20251119_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251119_extime_idx;


--
-- Name: zdata_trail_fitting_p20251119_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251119_pkey;


--
-- Name: zdata_trail_fitting_p20251119_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251119_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251120_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251120_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251120_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251120_cid_idx;


--
-- Name: zdata_trail_fitting_p20251120_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251120_extime_idx;


--
-- Name: zdata_trail_fitting_p20251120_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251120_pkey;


--
-- Name: zdata_trail_fitting_p20251120_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251120_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251121_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251121_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251121_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251121_cid_idx;


--
-- Name: zdata_trail_fitting_p20251121_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251121_extime_idx;


--
-- Name: zdata_trail_fitting_p20251121_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251121_pkey;


--
-- Name: zdata_trail_fitting_p20251121_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251121_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251122_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251122_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251122_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251122_cid_idx;


--
-- Name: zdata_trail_fitting_p20251122_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251122_extime_idx;


--
-- Name: zdata_trail_fitting_p20251122_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251122_pkey;


--
-- Name: zdata_trail_fitting_p20251122_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251122_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251123_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251123_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251123_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251123_cid_idx;


--
-- Name: zdata_trail_fitting_p20251123_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251123_extime_idx;


--
-- Name: zdata_trail_fitting_p20251123_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251123_pkey;


--
-- Name: zdata_trail_fitting_p20251123_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251123_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251124_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251124_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251124_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251124_cid_idx;


--
-- Name: zdata_trail_fitting_p20251124_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251124_extime_idx;


--
-- Name: zdata_trail_fitting_p20251124_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251124_pkey;


--
-- Name: zdata_trail_fitting_p20251124_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251124_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251125_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251125_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251125_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251125_cid_idx;


--
-- Name: zdata_trail_fitting_p20251125_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251125_extime_idx;


--
-- Name: zdata_trail_fitting_p20251125_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251125_pkey;


--
-- Name: zdata_trail_fitting_p20251125_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251125_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251126_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251126_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251126_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251126_cid_idx;


--
-- Name: zdata_trail_fitting_p20251126_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251126_extime_idx;


--
-- Name: zdata_trail_fitting_p20251126_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251126_pkey;


--
-- Name: zdata_trail_fitting_p20251126_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251126_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251127_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251127_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251127_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251127_cid_idx;


--
-- Name: zdata_trail_fitting_p20251127_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251127_extime_idx;


--
-- Name: zdata_trail_fitting_p20251127_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251127_pkey;


--
-- Name: zdata_trail_fitting_p20251127_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251127_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p20251128_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251128_cid_extime_key;


--
-- Name: zdata_trail_fitting_p20251128_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251128_cid_idx;


--
-- Name: zdata_trail_fitting_p20251128_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251128_extime_idx;


--
-- Name: zdata_trail_fitting_p20251128_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251128_pkey;


--
-- Name: zdata_trail_fitting_p20251128_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251128_plate_extime_idx;


--
-- Name: zdata_trail_fitting_patch_p202611_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_patch_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_patch_p202611_pkey;


--
-- Name: zdata_trail_fitting_patch_p202612_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_patch_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_patch_p202612_pkey;


--
-- Name: zdata_trail_fitting_patch_p202701_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_patch_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_patch_p202701_pkey;


--
-- Name: zdata_trail_fitting_patch_pdefault_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_patch_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_patch_pdefault_pkey;


--
-- Name: zdata_trail_fitting_pdefault_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_pdefault_cid_extime_key;


--
-- Name: zdata_trail_fitting_pdefault_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_pdefault_cid_idx;


--
-- Name: zdata_trail_fitting_pdefault_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_pdefault_extime_idx;


--
-- Name: zdata_trail_fitting_pdefault_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_pdefault_pkey;


--
-- Name: zdata_trail_fitting_pdefault_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_pdefault_plate_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202509_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202509_cid_idx;


--
-- Name: zdata_trail_fitting_v3_p202509_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202509_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202509_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_v3_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202509_pkey;


--
-- Name: zdata_trail_fitting_v3_p202509_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_plate_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202509_plate_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202510_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202510_cid_idx;


--
-- Name: zdata_trail_fitting_v3_p202510_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202510_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202510_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_v3_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202510_pkey;


--
-- Name: zdata_trail_fitting_v3_p202510_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_plate_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202510_plate_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202511_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202511_cid_idx;


--
-- Name: zdata_trail_fitting_v3_p202511_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202511_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202511_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_v3_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202511_pkey;


--
-- Name: zdata_trail_fitting_v3_p202511_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_plate_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202511_plate_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202611_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202611_cid_idx;


--
-- Name: zdata_trail_fitting_v3_p202611_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202611_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202611_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_v3_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202611_pkey;


--
-- Name: zdata_trail_fitting_v3_p202611_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_plate_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202611_plate_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202612_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202612_cid_idx;


--
-- Name: zdata_trail_fitting_v3_p202612_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202612_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202612_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_v3_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202612_pkey;


--
-- Name: zdata_trail_fitting_v3_p202612_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_plate_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202612_plate_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202701_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202701_cid_idx;


--
-- Name: zdata_trail_fitting_v3_p202701_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202701_extime_idx;


--
-- Name: zdata_trail_fitting_v3_p202701_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_v3_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202701_pkey;


--
-- Name: zdata_trail_fitting_v3_p202701_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_plate_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_p202701_plate_extime_idx;


--
-- Name: zdata_trail_fitting_v3_pdefault_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_pdefault_cid_idx;


--
-- Name: zdata_trail_fitting_v3_pdefault_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_pdefault_extime_idx;


--
-- Name: zdata_trail_fitting_v3_pdefault_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.zdata_trail_fitting_v3_pkey ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_pdefault_pkey;


--
-- Name: zdata_trail_fitting_v3_pdefault_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_trail_v3_plate_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_v3_pdefault_plate_extime_idx;


--
-- PostgreSQL database dump complete
--

\unrestrict I0h5ASlBDaKd7IeFgBKn4UHy8uh0VDbFWdJaJhWG4LdKAYAbZVv8cpLxt6484Gp


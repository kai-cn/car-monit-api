--
-- PostgreSQL database dump
--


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
-- Name: jl_data01; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA jl_data01;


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
    AS $$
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
    SELECT dl.location_code, dl.location_type, ds.section_code
      INTO loc_code, loc_type, sec_code
    FROM jl_data01.dim_location dl
    LEFT JOIN jl_data01.dim_section ds ON ds.section_id = dl.section_id
    WHERE dl.location_id = loc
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
-- Name: v3_add_column_if_absent(text, text, text, text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.v3_add_column_if_absent(p_table text, p_column text, p_type text, p_default text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_exists int;
BEGIN
    SELECT count(*) INTO v_exists
      FROM pg_attribute a
      JOIN pg_class c ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'jl_data01'
       AND c.relname = p_table
       AND a.attname = p_column
       AND a.attnum > 0
       AND NOT a.attisdropped;
    IF v_exists = 0 THEN
        EXECUTE 'ALTER TABLE jl_data01.' || quote_ident(p_table)
                || ' ADD COLUMN ' || quote_ident(p_column) || ' ' || p_type
                || CASE WHEN p_default IS NULL THEN '' ELSE ' DEFAULT ' || p_default END;
        RAISE NOTICE '[V3] 已新增列 %.%', p_table, p_column;
    END IF;
END $$;


--
-- Name: v3_copy_month(date, text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.v3_copy_month(p_month date, p_table text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_tables    text[] := ARRAY[
        'ods_rt_szdn_snapshot_flow_addcode',
        'ods_lwzxsfsj_fee_records_01',
        'zdata_trail_fitting'
    ];
    v_table     text;
    v_time_col  text;
    v_pk_col    text;
    v_src       text;
    v_dst       text;
    v_cols      text;
    v_count     bigint;
    v_done      bigint;
    v_month_end date;
BEGIN
    p_month := date_trunc('month', p_month)::date;
    v_month_end := (p_month + interval '1 month')::date;

    FOREACH v_table IN ARRAY v_tables LOOP
        IF p_table IS NOT NULL AND p_table <> v_table THEN
            CONTINUE;
        END IF;

        v_time_col := CASE v_table
            WHEN 'ods_rt_szdn_snapshot_flow_addcode' THEN 'snapshottime'
            WHEN 'ods_lwzxsfsj_fee_records_01'        THEN 'transtime'
            WHEN 'zdata_trail_fitting'                THEN 'extime'
        END;

        v_pk_col := CASE v_table
            WHEN 'zdata_trail_fitting' THEN 'cid'
            ELSE 'big_id'
        END;

        v_src := 'jl_data01.' || quote_ident(v_table);
        v_dst := 'jl_data01.' || quote_ident(v_table || '_v3');

        -- 影子表必须存在（用 pg_class 判断，兼容 openGauss/gsql）
        SELECT count(*) INTO v_done
          FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'jl_data01' AND c.relname = v_table || '_v3';
        IF v_done = 0 THEN
            RAISE EXCEPTION '影子表不存在，请先执行 001_shadow_schema.sql: %', v_dst;
        END IF;

        -- 已搬运则跳过
        SELECT count(*) INTO v_done
          FROM jl_data01.v3_migration_progress
         WHERE table_name = v_table
           AND month_start = p_month;
        IF v_done > 0 THEN
            RAISE NOTICE '[V3] 跳过已完成月份: % / %', v_table, to_char(p_month, 'YYYY-MM');
            CONTINUE;
        END IF;

        -- 只取源表列（收费表影子表额外有派生列，不能被 INSERT 列表包含）
        SELECT string_agg(quote_ident(a.attname), ', ' ORDER BY a.attnum)
          INTO v_cols
          FROM pg_attribute a
         WHERE a.attrelid = v_src::regclass
           AND a.attnum > 0
           AND NOT a.attisdropped;

        -- 按月搬运（半开区间，避免边界重复）
        EXECUTE 'INSERT INTO ' || v_dst || ' (' || v_cols || ')'
                || ' SELECT ' || v_cols || ' FROM ' || v_src
                || ' WHERE ' || quote_ident(v_time_col) || ' >= ' || quote_literal(p_month::text)
                || ' AND '   || quote_ident(v_time_col) || ' < '  || quote_literal(v_month_end::text)
                || ' AND NOT EXISTS (SELECT 1 FROM jl_data01.v3_migration_excluded_rows e '
                || 'WHERE e.table_name = ' || quote_literal(v_table)
                || ' AND e.pk = ' || quote_ident(v_pk_col) || ')';
        GET DIAGNOSTICS v_count = ROW_COUNT;

        -- 说明：收费派生车牌列不再由 SQL 兜底生成（颜色码单一事实源为 MySQL 字典 +
        -- Java 解析器/Flink）；迁移只搬原始列，派生列由后续 ETL/回灌按同一解析器补齐。

        -- openGauss 3.0 不支持 ON CONFLICT，改用 UPDATE + INSERT 保证幂等
        UPDATE jl_data01.v3_migration_progress
           SET rows_copied = v_count,
               finished_at = now()
         WHERE table_name = v_table
           AND month_start = p_month;
        IF NOT FOUND THEN
            INSERT INTO jl_data01.v3_migration_progress(table_name, month_start, rows_copied, finished_at)
            VALUES (v_table, p_month, v_count, now());
        END IF;

        RAISE NOTICE '[V3] 已搬运 % / % : % 行', v_table, to_char(p_month, 'YYYY-MM'), v_count;
    END LOOP;
END $$;


--
-- Name: v3_create_future_partitions(integer); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.v3_create_future_partitions(p_months integer DEFAULT 3) RETURNS void
    LANGUAGE plpgsql
    AS $_$
DECLARE
    v_tables   text[] := ARRAY[
        'ods_rt_szdn_snapshot_flow_addcode',
        'ods_lwzxsfsj_fee_records_01',
        'zdata_trail_fitting'
    ];
    v_table    text;
    v_parent   text;
    v_exists   int;
    v_month    date;
    v_end      date;
    v_month_end date;
    v_part     text;
    v_part_exists int;
    v_last_bound_text text;
    v_last_bound date;
BEGIN
    FOREACH v_table IN ARRAY v_tables LOOP
        -- 优先使用已切换的正式分区父表，否则维护影子分区父表
        SELECT jl_data01.v3_is_partitioned(v_table) INTO v_exists;
        IF v_exists > 0 THEN
            v_parent := v_table;
        ELSE
            SELECT jl_data01.v3_is_partitioned(v_table || '_v3') INTO v_exists;
            IF v_exists = 0 THEN
                RAISE NOTICE '[V3] 跳过（无分区父表）: %', v_table;
                CONTINUE;
            END IF;
            v_parent := v_table || '_v3';
        END IF;

        -- 现有最后分区上界（openGauss pg_partition.boundaries 为 text[] 上界）
        SELECT max((p.boundaries)[1]) INTO v_last_bound_text
          FROM pg_partition p
          JOIN pg_class c ON c.oid = p.parentid
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'jl_data01'
           AND c.relname = v_parent
           AND p.parttype = 'p';
        IF v_last_bound_text IS NULL THEN
            RAISE NOTICE '[V3] 跳过（无分区定义）: %', v_parent;
            CONTINUE;
        END IF;
        IF v_last_bound_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN
            RAISE NOTICE '[V3] 跳过（最后分区边界非日期，可能为 MAXVALUE）: % / %',
                v_parent, v_last_bound_text;
            CONTINUE;
        END IF;
        v_last_bound := v_last_bound_text::date;

        v_month := date_trunc('month', CURRENT_DATE)::date;
        v_end   := (date_trunc('month', CURRENT_DATE) + (p_months || ' months')::interval)::date;
        WHILE v_month < v_end LOOP
            v_month_end := (v_month + interval '1 month')::date;
            v_part := v_parent || '_p' || to_char(v_month, 'YYYYMM');

            SELECT count(*) INTO v_part_exists
              FROM pg_partition p
              JOIN pg_class c ON c.oid = p.parentid
              JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'jl_data01'
               AND c.relname = v_parent
               AND p.parttype = 'p'
               AND p.relname = v_part;

            IF v_part_exists > 0 THEN
                RAISE NOTICE '[V3] 分区已存在，跳过: %.%', v_parent, v_part;
            ELSIF v_month_end <= v_last_bound THEN
                RAISE NOTICE '[V3] 新分区上界未超过最后分区，跳过: %.% (last=%)',
                    v_parent, v_part, v_last_bound;
            ELSE
                EXECUTE 'ALTER TABLE jl_data01.' || quote_ident(v_parent)
                        || ' ADD PARTITION ' || quote_ident(v_part)
                        || ' VALUES LESS THAN (' || quote_literal(v_month_end::text) || ')';
                v_last_bound := v_month_end;
                RAISE NOTICE '[V3] 已新增分区: %.% (upper=%)', v_parent, v_part, v_month_end;
            END IF;
            v_month := v_month_end;
        END LOOP;
        RAISE NOTICE '[V3] 预建完成: % 最后上界=%', v_parent, v_last_bound;
    END LOOP;
END $_$;


--
-- Name: v3_create_index_any(text, text, text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.v3_create_index_any(p_table text, p_index text, p_columns text) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_exists int;
BEGIN
    SELECT count(*) INTO v_exists
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'jl_data01'
       AND c.relname = p_index
       AND c.relkind IN ('i', 'I');
    IF v_exists > 0 THEN
        RAISE NOTICE '[V3] 索引已存在，跳过: %.%', p_table, p_index;
        RETURN;
    END IF;

    EXECUTE 'CREATE INDEX ' || quote_ident(p_index)
            || ' ON jl_data01.' || quote_ident(p_table)
            || ' (' || p_columns || ') LOCAL';
    RAISE NOTICE '[V3] 索引已创建（LOCAL）: %.%', p_table, p_index;
END $$;


--
-- Name: v3_create_index_if_absent(text, text, text, text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.v3_create_index_if_absent(p_table text, p_index text, p_columns text, p_where text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_exists int;
BEGIN
    SELECT count(*) INTO v_exists
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'jl_data01'
       AND c.relname = p_index
       AND c.relkind IN ('i', 'I');
    IF v_exists = 0 THEN
        EXECUTE 'CREATE INDEX ' || quote_ident(p_index)
                || ' ON jl_data01.' || quote_ident(p_table)
                || ' (' || p_columns || ')'
                || CASE WHEN p_where IS NULL THEN '' ELSE ' WHERE ' || p_where END;
        RAISE NOTICE '[V3] 索引已创建: %.%', p_table, p_index;
    END IF;
END $$;


--
-- Name: v3_create_shadow_partitioned(text, text, text, text, integer, integer); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.v3_create_shadow_partitioned(p_src_table text, p_dst_table text, p_time_col text, p_pk_col text, p_fillfactor integer, p_precreate_months integer) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_src_rel      text;
    v_cols         text;
    v_parts        text;
    v_start_month  date;
    v_end_month    date;
    v_month        date;
    v_month_end    date;
    v_exists       int;
    v_null_time_count bigint;
    v_null_pk_count   bigint;
    v_excluded_count  bigint;
    v_unaccounted     bigint;
BEGIN
    v_src_rel := quote_ident('jl_data01') || '.' || quote_ident(p_src_table);

    -- 源表存在性检查
    SELECT count(*) INTO v_exists
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'jl_data01'
       AND c.relname = p_src_table
       AND c.relkind IN ('r', 'p');
    IF v_exists = 0 THEN
        RAISE EXCEPTION '源表不存在: %', v_src_rel;
    END IF;

    -- 影子表已存在则跳过
    SELECT count(*) INTO v_exists
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'jl_data01'
       AND c.relname = p_dst_table;
    IF v_exists > 0 THEN
        RAISE NOTICE '影子表已存在，跳过: %', p_dst_table;
        RETURN;
    END IF;

    -- NULL 前置校验/报告：时间列 NULL 必须先备份并显式排除（000_null_time_exclusion.sql），
    -- 不允许静默丢弃；主键 NULL 无法按 pk 排除，直接中止。
    EXECUTE 'SELECT count(*) FROM ' || v_src_rel
            || ' WHERE ' || quote_ident(p_time_col) || ' IS NULL'
       INTO v_null_time_count;
    EXECUTE 'SELECT count(*) FROM ' || v_src_rel
            || ' WHERE ' || quote_ident(p_pk_col) || ' IS NULL'
       INTO v_null_pk_count;
    IF v_null_pk_count > 0 THEN
        RAISE EXCEPTION '源表 % 存在主键 NULL % 行，无法按 pk 备份/排除，请先清洗主键',
            v_src_rel, v_null_pk_count;
    END IF;

    IF v_null_time_count > 0 THEN
        EXECUTE 'SELECT count(*) FROM ' || v_src_rel || ' s WHERE s.'
                || quote_ident(p_time_col) || ' IS NULL AND EXISTS ('
                || 'SELECT 1 FROM jl_data01.v3_migration_excluded_rows e '
                || 'WHERE e.table_name = ' || quote_literal(p_src_table)
                || ' AND e.pk = s.' || quote_ident(p_pk_col) || ')'
           INTO v_excluded_count;
        v_unaccounted := v_null_time_count - v_excluded_count;
        RAISE NOTICE '[V3迁移预检] %: 时间列 NULL 总数=%, 已备份并显式排除=%, 未处理=%',
            p_src_table, v_null_time_count, v_excluded_count, v_unaccounted;
        IF v_unaccounted > 0 THEN
            RAISE EXCEPTION '源表 % 仍有 % 行时间列 NULL 未处置；请先执行 000_null_time_exclusion.sql 备份并标记排除',
                p_src_table, v_unaccounted;
        END IF;
    ELSE
        RAISE NOTICE '[V3迁移预检] %: 时间列 NULL=0，无排除行', p_src_table;
    END IF;

    -- 从源表动态克隆全部列定义（保留 varchar 长度 / numeric 精度 / text[] 等）
    SELECT string_agg(
               quote_ident(a.attname) || ' ' || format_type(a.atttypid, a.atttypmod),
               ', ' ORDER BY a.attnum)
      INTO v_cols
      FROM pg_attribute a
     WHERE a.attrelid = v_src_rel::regclass
       AND a.attnum > 0
       AND NOT a.attisdropped;

    IF v_cols IS NULL THEN
        RAISE EXCEPTION '无法读取源表列定义: %', v_src_rel;
    END IF;

    -- 分区范围：源表最早月 ~ 最晚月 + 预建月数；空表从当前月起
    EXECUTE 'SELECT date_trunc(''month'', min(' || quote_ident(p_time_col) || '))::date FROM ' || v_src_rel
       INTO v_start_month;
    IF v_start_month IS NULL THEN
        v_start_month := date_trunc('month', CURRENT_DATE)::date;
    END IF;

    EXECUTE 'SELECT date_trunc(''month'', max(' || quote_ident(p_time_col) || '))::date FROM ' || v_src_rel
       INTO v_end_month;
    IF v_end_month IS NULL THEN
        v_end_month := date_trunc('month', CURRENT_DATE)::date;
    END IF;
    IF v_end_month < date_trunc('month', CURRENT_DATE)::date THEN
        v_end_month := date_trunc('month', CURRENT_DATE)::date;
    END IF;

    -- 建影子分区表：分区表唯一约束必须包含分区键，主键用 (pk, time)
    -- openGauss 3.0 实测约束（见 decisions-v3.md D15）：
    --   1) PARTITION BY RANGE 后必须紧跟至少一个 PARTITION 定义，不能先建空分区表；
    --   2) 分区必须在 CREATE TABLE 内用 VALUES LESS THAN 声明；
    --   3) 不支持 CREATE TABLE ... PARTITION OF ... FOR VALUES FROM/TO；
    --   4) 不支持在 PARTITION BY 后追加 WITH (fillfactor)。
    -- 因此这里一次性构建“历史月 ~ 预建月”的完整分区列表；未来月由
    -- 005_partition_maintenance.sql 用 ALTER TABLE ... ADD PARTITION 追加。
    v_month := v_start_month;
    v_parts := '';
    WHILE v_month <= (v_end_month + (p_precreate_months || ' months')::interval)::date LOOP
        v_month_end := (v_month + interval '1 month')::date;
        v_parts := v_parts
                || CASE WHEN v_parts = '' THEN '' ELSE ', ' END
                || 'PARTITION ' || quote_ident(p_dst_table || '_p' || to_char(v_month, 'YYYYMM'))
                || ' VALUES LESS THAN (' || quote_literal(v_month_end::text) || ')';
        v_month := v_month_end;
    END LOOP;

    EXECUTE 'CREATE TABLE jl_data01.' || quote_ident(p_dst_table) || ' ('
            || v_cols
            || ', PRIMARY KEY (' || quote_ident(p_pk_col) || ', ' || quote_ident(p_time_col) || '))'
            || ' PARTITION BY RANGE (' || quote_ident(p_time_col) || ') ('
            || v_parts || ')';

    -- 分区键 / 主键 NOT NULL（父表设置，自动继承到分区）
    EXECUTE 'ALTER TABLE jl_data01.' || quote_ident(p_dst_table)
            || ' ALTER COLUMN ' || quote_ident(p_time_col) || ' SET NOT NULL';
    EXECUTE 'ALTER TABLE jl_data01.' || quote_ident(p_dst_table)
            || ' ALTER COLUMN ' || quote_ident(p_pk_col) || ' SET NOT NULL';

    -- 说明：时间/组织/车牌索引统一在 006_post_copy_indexes.sql 中、数据搬运完成后创建，
    -- 避免 8 亿行搬运期间持续维护索引；影子表搬运阶段不承载查询，无需索引。

    -- 自动清理参数（大分区表降低阈值，设计 §2.5）
    BEGIN
        EXECUTE 'ALTER TABLE jl_data01.' || quote_ident(p_dst_table)
                || ' SET (autovacuum_vacuum_scale_factor = 0.02,'
                || ' autovacuum_analyze_scale_factor = 0.01)';
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE '[V3] 设置 autovacuum 参数失败（可忽略）: %', SQLERRM;
    END;

    RAISE NOTICE '[V3] 影子分区表已创建: %, 分区 % ~ %',
        p_dst_table, v_start_month, v_end_month;
END $$;


--
-- Name: v3_detach_old_partitions(integer, text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.v3_detach_old_partitions(p_keep_months integer DEFAULT 13, p_confirm text DEFAULT 'NO'::text) RETURNS integer
    LANGUAGE plpgsql
    AS $_$
DECLARE
    v_tables    text[] := ARRAY[
        'ods_rt_szdn_snapshot_flow_addcode',
        'ods_lwzxsfsj_fee_records_01',
        'zdata_trail_fitting'
    ];
    v_table     text;
    v_parent    text;
    v_time_col  text;
    v_exists    int;
    v_cutoff    date;
    v_part      text;
    v_ym        text;
    v_start     date;
    v_end       date;
    v_archive   text;
    v_arch_exists int;
    v_count     int := 0;
BEGIN
    IF upper(p_confirm) <> 'YES' THEN
        RAISE EXCEPTION '归档会 DROP PARTITION（先复制到归档表），请使用 confirm=YES';
    END IF;

    v_cutoff := (date_trunc('month', CURRENT_DATE) - (p_keep_months || ' months')::interval)::date;

    FOREACH v_table IN ARRAY v_tables LOOP
        SELECT jl_data01.v3_is_partitioned(v_table) INTO v_exists;
        IF v_exists > 0 THEN
            v_parent := v_table;
        ELSE
            SELECT jl_data01.v3_is_partitioned(v_table || '_v3') INTO v_exists;
            IF v_exists = 0 THEN
                RAISE NOTICE '[V3] 跳过（无分区父表）: %', v_table;
                CONTINUE;
            END IF;
            v_parent := v_table || '_v3';
        END IF;

        v_time_col := CASE v_table
            WHEN 'ods_rt_szdn_snapshot_flow_addcode' THEN 'snapshottime'
            WHEN 'ods_lwzxsfsj_fee_records_01'        THEN 'transtime'
            WHEN 'zdata_trail_fitting'                THEN 'extime'
        END;

        FOR v_part IN
            SELECT p.relname
              FROM pg_partition p
              JOIN pg_class c ON c.oid = p.parentid
              JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'jl_data01'
               AND c.relname = v_parent
               AND p.parttype = 'p'
             ORDER BY p.relname
        LOOP
            v_ym := substring(v_part from '([0-9]{6})$');
            IF v_ym IS NULL THEN
                CONTINUE;
            END IF;
            v_start := to_date(v_ym || '01', 'YYYYMMDD');
            v_end   := (v_start + interval '1 month')::date;
            IF v_start >= v_cutoff THEN
                CONTINUE;
            END IF;

            v_archive := v_parent || '_archive_' || v_ym;
            SELECT count(*) INTO v_arch_exists
              FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'jl_data01' AND c.relname = v_archive;
            IF v_arch_exists > 0 THEN
                RAISE NOTICE '[V3] 归档表已存在，跳过: %', v_archive;
                CONTINUE;
            END IF;

            -- openGauss 3.0 无 DETACH：先按分区范围 COPY 到独立归档表，再 DROP 分区
            EXECUTE 'CREATE TABLE jl_data01.' || quote_ident(v_archive)
                    || ' AS SELECT * FROM jl_data01.' || quote_ident(v_parent)
                    || ' WHERE ' || quote_ident(v_time_col) || ' >= ' || quote_literal(v_start::text)
                    || ' AND ' || quote_ident(v_time_col) || ' < ' || quote_literal(v_end::text);
            EXECUTE 'ALTER TABLE jl_data01.' || quote_ident(v_parent)
                    || ' DROP PARTITION ' || quote_ident(v_part);
            v_count := v_count + 1;
            RAISE NOTICE '[V3] 已归档分区: % -> %（%）', v_part, v_archive, v_ym;
        END LOOP;
    END LOOP;

    RAISE NOTICE '[V3] 归档分区总数: %（保留最近 % 个月热数据）', v_count, p_keep_months;
    RETURN v_count;
END $_$;


--
-- Name: v3_is_partitioned(text); Type: FUNCTION; Schema: jl_data01; Owner: -
--

CREATE FUNCTION jl_data01.v3_is_partitioned(p_table text) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_count int;
BEGIN
    SELECT count(*) INTO v_count
      FROM pg_partition p
      JOIN pg_class c ON c.oid = p.parentid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'jl_data01'
       AND c.relname = p_table
       AND p.parttype = 'r';
    RETURN v_count;
END $$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: car_info; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.car_info (
    id character varying(50) NOT NULL,
    car_no character varying(100),
    car_type character varying(50),
    car_vehicle character varying(50),
    car_num integer,
    escaped_type character varying(50),
    escaped_type_name character varying(200),
    escaped_amount numeric(19,2),
    escaped_num integer,
    return_amount numeric(19,2),
    total_amount numeric(19,2),
    charge_amount numeric(19,2),
    dif_amount numeric(19,2),
    is_white character varying(10) DEFAULT '0'::character varying,
    white_remark character varying(500),
    file_ids character varying(500),
    brand character varying(100),
    plate_color character varying(10),
    plate_type character varying(100),
    car_color character varying(100),
    data_source character varying(10),
    data_source_name character varying(100),
    last_pass_time date,
    last_pass_picture character varying(500),
    last_pass_type character varying(100),
    last_pass_address character varying(100),
    last_pass_longitude character varying(100),
    last_pass_latitude character varying(100),
    last_pass_cardirection character varying(100),
    road_section_id character varying(100),
    section_code character varying(128),
    road_section_name character varying(100),
    next_pass_time date,
    next_pass_type character varying(100),
    next_pass_address character varying(100),
    next_pass_longitude character varying(100),
    next_pass_latitude character varying(100),
    track_id character varying(100),
    track_josn text,
    org_id character varying(100),
    org_code character varying(128),
    org_name character varying(100),
    gantry_code text,
    road_code character varying(128),
    road_name character varying(128),
    toll_code character varying(128),
    toll_name character varying(128),
    link_name character varying(50),
    link_phone character varying(50),
    fwqbm character varying(255),
    fwqmc character varying(255),
    back_col1 character varying(100),
    back_col2 character varying(100),
    remark character varying(500),
    status character varying(10) DEFAULT '0'::character varying,
    sort integer,
    eps_id bigint,
    del_flag character(1) DEFAULT '0'::bpchar,
    create_by bigint,
    create_time date,
    update_by bigint,
    update_time date,
    tenant_id bigint
);


--
-- Name: TABLE car_info; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.car_info IS '车辆信息';


--
-- Name: COLUMN car_info.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.id IS '主键';


--
-- Name: COLUMN car_info.car_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.car_no IS '车牌号';


--
-- Name: COLUMN car_info.car_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.car_type IS '车型';


--
-- Name: COLUMN car_info.car_vehicle; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.car_vehicle IS '车种';


--
-- Name: COLUMN car_info.car_num; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.car_num IS '轴数';


--
-- Name: COLUMN car_info.escaped_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.escaped_type IS '逃费类型（字典：1少轴2屏蔽3货车客标4有入无出5绿通换挂）';


--
-- Name: COLUMN car_info.escaped_type_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.escaped_type_name IS '逃费类型名称';


--
-- Name: COLUMN car_info.escaped_amount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.escaped_amount IS '逃费金额（元）';


--
-- Name: COLUMN car_info.escaped_num; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.escaped_num IS '逃费次数(反改)';


--
-- Name: COLUMN car_info.return_amount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.return_amount IS '累计追缴金额（元）';


--
-- Name: COLUMN car_info.total_amount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.total_amount IS '应缴金额';


--
-- Name: COLUMN car_info.charge_amount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.charge_amount IS '收费金额';


--
-- Name: COLUMN car_info.dif_amount; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.dif_amount IS '差额';


--
-- Name: COLUMN car_info.is_white; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.is_white IS '是否在白名单（0否1是）';


--
-- Name: COLUMN car_info.white_remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.white_remark IS '白名单原因';


--
-- Name: COLUMN car_info.file_ids; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.file_ids IS '图片(附件ids)';


--
-- Name: COLUMN car_info.brand; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.brand IS '车辆品牌';


--
-- Name: COLUMN car_info.plate_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.plate_color IS '车牌颜色（字典：1白色2黑色）';


--
-- Name: COLUMN car_info.plate_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.plate_type IS '车牌类型';


--
-- Name: COLUMN car_info.car_color; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.car_color IS '车辆颜色（字典：1白色2黑色）';


--
-- Name: COLUMN car_info.data_source; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.data_source IS '数据来源(1?架抓拍2收费站抓拍)3服务区抓拍)4省界抓拍)';


--
-- Name: COLUMN car_info.data_source_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.data_source_name IS '来源名称';


--
-- Name: COLUMN car_info.last_pass_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.last_pass_time IS '最后通行时间';


--
-- Name: COLUMN car_info.last_pass_picture; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.last_pass_picture IS '最后通行图片';


--
-- Name: COLUMN car_info.last_pass_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.last_pass_type IS '最后通行类型(1?架2收费拍)3服务区)';


--
-- Name: COLUMN car_info.last_pass_address; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.last_pass_address IS '最后通行地址';


--
-- Name: COLUMN car_info.last_pass_longitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.last_pass_longitude IS '最后通行经度';


--
-- Name: COLUMN car_info.last_pass_latitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.last_pass_latitude IS '最后通行维度';


--
-- Name: COLUMN car_info.last_pass_cardirection; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.last_pass_cardirection IS '驾驶(1上行2下行3未知)';


--
-- Name: COLUMN car_info.road_section_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.road_section_id IS '管理中心路段id';


--
-- Name: COLUMN car_info.section_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.section_code IS '所属路段编码';


--
-- Name: COLUMN car_info.road_section_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.road_section_name IS '管理中心路段名称';


--
-- Name: COLUMN car_info.next_pass_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.next_pass_time IS '预计下一个通行时间';


--
-- Name: COLUMN car_info.next_pass_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.next_pass_type IS '预计下一个通行类型';


--
-- Name: COLUMN car_info.next_pass_address; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.next_pass_address IS '预计下一个通行地址';


--
-- Name: COLUMN car_info.next_pass_longitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.next_pass_longitude IS '预计下一个通行经度';


--
-- Name: COLUMN car_info.next_pass_latitude; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.next_pass_latitude IS '预计下一个通行维度';


--
-- Name: COLUMN car_info.track_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.track_id IS '行驶轨迹id';


--
-- Name: COLUMN car_info.track_josn; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.track_josn IS '行驶轨迹josn';


--
-- Name: COLUMN car_info.org_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.org_id IS '管理中心id';


--
-- Name: COLUMN car_info.org_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.org_code IS '所属管理中心机构编码';


--
-- Name: COLUMN car_info.org_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.org_name IS '管理中心名称';


--
-- Name: COLUMN car_info.gantry_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.gantry_code IS '门架编号（分离）';


--
-- Name: COLUMN car_info.road_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.road_code IS '所属路线编码';


--
-- Name: COLUMN car_info.road_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.road_name IS '所属路线名称';


--
-- Name: COLUMN car_info.toll_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.toll_code IS '所属收费站编码';


--
-- Name: COLUMN car_info.toll_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.toll_name IS '所属收费站名称';


--
-- Name: COLUMN car_info.link_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.link_name IS '司机名称';


--
-- Name: COLUMN car_info.link_phone; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.link_phone IS '联系方式';


--
-- Name: COLUMN car_info.fwqbm; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.fwqbm IS '服务区编码';


--
-- Name: COLUMN car_info.fwqmc; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.fwqmc IS '服务区名称';


--
-- Name: COLUMN car_info.back_col1; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.back_col1 IS '备用字段1';


--
-- Name: COLUMN car_info.back_col2; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.back_col2 IS '备用字段2';


--
-- Name: COLUMN car_info.remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.remark IS '备注';


--
-- Name: COLUMN car_info.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.status IS '状态（0正常1停用）';


--
-- Name: COLUMN car_info.sort; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.sort IS '排序';


--
-- Name: COLUMN car_info.eps_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.eps_id IS '创建人所在单位或科室';


--
-- Name: COLUMN car_info.del_flag; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.del_flag IS '删除标志（0存在 1删除）';


--
-- Name: COLUMN car_info.create_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.create_by IS '创建人';


--
-- Name: COLUMN car_info.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.create_time IS '创建时间';


--
-- Name: COLUMN car_info.update_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.update_by IS '更新人';


--
-- Name: COLUMN car_info.update_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.update_time IS '更新时间';


--
-- Name: COLUMN car_info.tenant_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.car_info.tenant_id IS '租户单位ID';


--
-- Name: dim_gantry; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dim_gantry (
    gantry_id smallint NOT NULL,
    gantry_code character varying(32) NOT NULL,
    gantry_name character varying(128),
    road_id smallint,
    section_id smallint,
    toll_id smallint,
    org_id smallint,
    hex_code character varying(32),
    pile_no character varying(32),
    lon integer,
    lat integer,
    device_ip integer
);


--
-- Name: TABLE dim_gantry; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dim_gantry IS '门架维度：来源 ods_szdn_gantry/gantry_ip/location_dict/事实表（addcode、fee.gantryid 补码）';


--
-- Name: dim_location; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dim_location (
    location_id integer NOT NULL,
    location_type smallint,
    location_code character varying(64),
    name character varying(128),
    road_id smallint,
    section_id smallint,
    toll_id smallint,
    org_id smallint,
    pile_no character varying(32),
    lon integer,
    lat integer,
    device_ip integer
);


--
-- Name: TABLE dim_location; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dim_location IS '轨迹点位置字典：zdata_location_dict(1644) 沿用原 id + gantry 补码 + 轨迹点/称重未收录位置兜底';


--
-- Name: dim_obu; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dim_obu (
    obu_id integer NOT NULL,
    obu_sn character varying(32),
    obu_mac bytea,
    plate character varying(16)
);


--
-- Name: TABLE dim_obu; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dim_obu IS 'OBU 维度（来源：fee_records.obusn/obumac 382 个 distinct）';


--
-- Name: dim_org; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dim_org (
    org_id smallint NOT NULL,
    org_code character varying(32) NOT NULL,
    org_name character varying(128)
);


--
-- Name: TABLE dim_org; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dim_org IS '管理机构维度（来源：ods_yhgl_v_base_org/location_dict/事实表 orgcode+orgname）';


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
-- Name: dim_road; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dim_road (
    road_id smallint NOT NULL,
    road_code character varying(32) NOT NULL,
    road_name character varying(128)
);


--
-- Name: TABLE dim_road; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dim_road IS '路段维度（opt2 迁移落地；来源：gantry/section/service/location_dict/事实表 roadcode+roadname）';


--
-- Name: dim_section; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dim_section (
    section_id smallint NOT NULL,
    section_code character varying(32) NOT NULL,
    section_name character varying(128)
);


--
-- Name: TABLE dim_section; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dim_section IS '片区/路段段维度（来源：ods_szdn_section/location_dict/事实表 sectioncode+sectionname）';


--
-- Name: dim_service_area; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dim_service_area (
    service_id smallint NOT NULL,
    service_code character varying(32) NOT NULL,
    service_name character varying(128),
    ip_address integer
);


--
-- Name: TABLE dim_service_area; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dim_service_area IS '服务区维度（补 service_code 列；来源 ods_szdn_service + zdata_location_dict service）';


--
-- Name: dim_toll; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dim_toll (
    toll_id smallint NOT NULL,
    toll_code character varying(32) NOT NULL,
    toll_name character varying(128),
    org_id smallint,
    hex_code character varying(32),
    source character varying(32)
);


--
-- Name: TABLE dim_toll; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dim_toll IS '收费站维度（来源：ods_szdn_toll/zdata_location_dict/事实表站码+站名/收费流水 entollstationhex 补码）';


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
-- Name: dws_escape_daily; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dws_escape_daily (
    stat_date date NOT NULL,
    org_id character varying(32) NOT NULL,
    escaped_type character varying(32) NOT NULL,
    cnt bigint DEFAULT 0 NOT NULL,
    amount numeric(18,2) DEFAULT 0 NOT NULL,
    car_cnt bigint DEFAULT 0 NOT NULL
);


--
-- Name: TABLE dws_escape_daily; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dws_escape_daily IS '大屏逃费日汇总：按 stat_date + org_id + escaped_type；car_cnt 为去重近似值';


--
-- Name: dws_income_daily; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dws_income_daily (
    stat_date date NOT NULL,
    org_id character varying(32) NOT NULL,
    org_name character varying(100),
    query_type character varying(8) NOT NULL,
    amount numeric(18,2) DEFAULT 0 NOT NULL,
    car_cnt bigint DEFAULT 0 NOT NULL
);


--
-- Name: TABLE dws_income_daily; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dws_income_daily IS '大屏堵漏增收日汇总：query_type=suo/zhan；同时作为 carAudit 的已完成口径';


--
-- Name: dws_warning_section_daily; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.dws_warning_section_daily (
    stat_date date NOT NULL,
    road_code character varying(32) NOT NULL,
    section_code character varying(32) NOT NULL,
    warning_cnt bigint DEFAULT 0 NOT NULL
);


--
-- Name: TABLE dws_warning_section_daily; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.dws_warning_section_daily IS '大屏路段预警日汇总：用于 warning-top；Top-N 由查询层排序计算';


--
-- Name: gen_table; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.gen_table (
    table_id bigint NOT NULL,
    table_name character varying(200),
    table_comment character varying(500),
    sub_table_name character varying(64),
    sub_table_fk_name character varying(64),
    class_name character varying(100),
    tpl_category character varying(200),
    tpl_web_type character varying(30),
    package_name character varying(100),
    module_name character varying(30),
    business_name character varying(30),
    function_name character varying(50),
    function_author character varying(50),
    gen_type character(1),
    gen_path character varying(200),
    options character varying(1000),
    create_by character varying(64),
    create_time timestamp(6) without time zone,
    update_by character varying(64),
    update_time timestamp(6) without time zone,
    remark character varying(500)
);


--
-- Name: TABLE gen_table; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.gen_table IS '代码生成业务表';


--
-- Name: COLUMN gen_table.table_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.table_id IS '编号';


--
-- Name: COLUMN gen_table.table_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.table_name IS '表名称';


--
-- Name: COLUMN gen_table.table_comment; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.table_comment IS '表描述';


--
-- Name: COLUMN gen_table.sub_table_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.sub_table_name IS '关联子表的表名';


--
-- Name: COLUMN gen_table.sub_table_fk_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.sub_table_fk_name IS '子表关联的外键名';


--
-- Name: COLUMN gen_table.class_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.class_name IS '实体类名称';


--
-- Name: COLUMN gen_table.tpl_category; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.tpl_category IS '使用的模板（crud单表操作 tree树表操作）';


--
-- Name: COLUMN gen_table.tpl_web_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.tpl_web_type IS '前端模板类型（element-ui模版 element-plus模版）';


--
-- Name: COLUMN gen_table.package_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.package_name IS '生成包路径';


--
-- Name: COLUMN gen_table.module_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.module_name IS '生成模块名';


--
-- Name: COLUMN gen_table.business_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.business_name IS '生成业务名';


--
-- Name: COLUMN gen_table.function_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.function_name IS '生成功能名';


--
-- Name: COLUMN gen_table.function_author; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.function_author IS '生成功能作者';


--
-- Name: COLUMN gen_table.gen_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.gen_type IS '生成代码方式（0zip压缩包 1自定义路径）';


--
-- Name: COLUMN gen_table.gen_path; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.gen_path IS '生成路径（不填默认项目路径）';


--
-- Name: COLUMN gen_table.options; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.options IS '其它生成选项';


--
-- Name: COLUMN gen_table.create_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.create_by IS '创建者';


--
-- Name: COLUMN gen_table.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.create_time IS '创建时间';


--
-- Name: COLUMN gen_table.update_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.update_by IS '更新者';


--
-- Name: COLUMN gen_table.update_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.update_time IS '更新时间';


--
-- Name: COLUMN gen_table.remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table.remark IS '备注';


--
-- Name: gen_table_column; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.gen_table_column (
    column_id bigint NOT NULL,
    table_id character varying(64),
    column_name character varying(200),
    column_comment character varying(500),
    column_type character varying(100),
    java_type character varying(500),
    java_field character varying(200),
    is_pk character(1),
    is_increment character(1),
    is_required character(1),
    is_insert character(1),
    is_edit character(1),
    is_list character(1),
    is_query character(1),
    query_type character varying(200),
    html_type character varying(200),
    dict_type character varying(200) DEFAULT ''::character varying,
    sort integer,
    create_by character varying(64),
    create_time timestamp(6) without time zone,
    update_by character varying(64),
    update_time timestamp(6) without time zone
);


--
-- Name: TABLE gen_table_column; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.gen_table_column IS '代码生成业务表字段';


--
-- Name: COLUMN gen_table_column.column_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.column_id IS '编号';


--
-- Name: COLUMN gen_table_column.table_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.table_id IS '归属表编号';


--
-- Name: COLUMN gen_table_column.column_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.column_name IS '列名称';


--
-- Name: COLUMN gen_table_column.column_comment; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.column_comment IS '列描述';


--
-- Name: COLUMN gen_table_column.column_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.column_type IS '列类型';


--
-- Name: COLUMN gen_table_column.java_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.java_type IS 'JAVA类型';


--
-- Name: COLUMN gen_table_column.java_field; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.java_field IS 'JAVA字段名';


--
-- Name: COLUMN gen_table_column.is_pk; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.is_pk IS '是否主键（1是）';


--
-- Name: COLUMN gen_table_column.is_increment; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.is_increment IS '是否自增（1是）';


--
-- Name: COLUMN gen_table_column.is_required; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.is_required IS '是否必填（1是）';


--
-- Name: COLUMN gen_table_column.is_insert; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.is_insert IS '是否为插入字段（1是）';


--
-- Name: COLUMN gen_table_column.is_edit; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.is_edit IS '是否编辑字段（1是）';


--
-- Name: COLUMN gen_table_column.is_list; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.is_list IS '是否列表字段（1是）';


--
-- Name: COLUMN gen_table_column.is_query; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.is_query IS '是否查询字段（1是）';


--
-- Name: COLUMN gen_table_column.query_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.query_type IS '查询方式（等于、不等于、大于、小于、范围）';


--
-- Name: COLUMN gen_table_column.html_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.html_type IS '显示类型（文本框、文本域、下拉框、复选框、单选框、日期控件）';


--
-- Name: COLUMN gen_table_column.dict_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.dict_type IS '字典类型';


--
-- Name: COLUMN gen_table_column.sort; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.sort IS '排序';


--
-- Name: COLUMN gen_table_column.create_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.create_by IS '创建者';


--
-- Name: COLUMN gen_table_column.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.create_time IS '创建时间';


--
-- Name: COLUMN gen_table_column.update_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.update_by IS '更新者';


--
-- Name: COLUMN gen_table_column.update_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.gen_table_column.update_time IS '更新时间';


--
-- Name: gen_table_column_column_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.gen_table_column_column_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: gen_table_column_column_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.gen_table_column_column_id_seq OWNED BY jl_data01.gen_table_column.column_id;


--
-- Name: gen_table_table_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.gen_table_table_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: gen_table_table_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.gen_table_table_id_seq OWNED BY jl_data01.gen_table.table_id;


--
-- Name: kafka_message_record; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.kafka_message_record (
    id character varying(64) NOT NULL,
    data_id character varying(64) NOT NULL,
    topic character varying(255) NOT NULL,
    message_json text NOT NULL,
    status integer DEFAULT 0,
    retry_count integer DEFAULT 0,
    create_time timestamp(6) without time zone DEFAULT public.pg_systimestamp(),
    send_time timestamp(6) without time zone,
    error_msg text
);


--
-- Name: COLUMN kafka_message_record.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.kafka_message_record.id IS '消息ID';


--
-- Name: COLUMN kafka_message_record.data_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.kafka_message_record.data_id IS '业务数据ID';


--
-- Name: COLUMN kafka_message_record.topic; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.kafka_message_record.topic IS 'Kafka主题';


--
-- Name: COLUMN kafka_message_record.message_json; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.kafka_message_record.message_json IS '消息内容JSON';


--
-- Name: COLUMN kafka_message_record.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.kafka_message_record.status IS '0:待发送, 1:发送成功, 2:发送失败';


--
-- Name: COLUMN kafka_message_record.retry_count; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.kafka_message_record.retry_count IS '重试次数';


--
-- Name: COLUMN kafka_message_record.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.kafka_message_record.create_time IS '创建时间';


--
-- Name: COLUMN kafka_message_record.send_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.kafka_message_record.send_time IS '发送时间';


--
-- Name: COLUMN kafka_message_record.error_msg; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.kafka_message_record.error_msg IS '错误信息';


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
    crosstime timestamp(6) without time zone,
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
    cid uuid
);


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
    cid uuid
);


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
    org_id smallint,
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
-- Name: ods_rt_szdn_snapshot_flow_addcode_null_time_backup; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode_null_time_backup (
    big_id character varying(50),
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
    id character varying(50) NOT NULL,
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
    gantry_name_alias character varying(1020)
);


--
-- Name: TABLE ods_szdn_gantry; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_gantry IS '门架信息表';


--
-- Name: COLUMN ods_szdn_gantry.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry.id IS '主键';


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
-- Name: ods_szdn_gantry_ip; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_gantry_ip (
    id bigint NOT NULL,
    gantry_code character varying(64) NOT NULL,
    gantry_name character varying(128) NOT NULL,
    org_code character varying(64) NOT NULL,
    ip character varying(64) NOT NULL,
    brand character varying(64),
    type character varying(10)
);


--
-- Name: TABLE ods_szdn_gantry_ip; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_gantry_ip IS '省界设备ip表';


--
-- Name: COLUMN ods_szdn_gantry_ip.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.id IS '主键';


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
-- Name: COLUMN ods_szdn_gantry_ip.type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_gantry_ip.type IS '类型1是省界门架';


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
-- Name: ods_szdn_section; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_section (
    id character varying(50) NOT NULL,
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
    open_date timestamp(0) without time zone
);


--
-- Name: TABLE ods_szdn_section; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_section IS '路段信息表';


--
-- Name: COLUMN ods_szdn_section.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_section.id IS '主键';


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
    business_date timestamp(6) without time zone,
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
    service_alias_name character varying(255)
);


--
-- Name: TABLE ods_szdn_service; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_service IS '服务区信息表';


--
-- Name: COLUMN ods_szdn_service.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_service.id IS '主键';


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
-- Name: ods_szdn_toll; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_toll (
    id character varying(50) NOT NULL,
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
    is_access character(1)
);


--
-- Name: TABLE ods_szdn_toll; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_szdn_toll IS '收费站基础信息';


--
-- Name: COLUMN ods_szdn_toll.id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.ods_szdn_toll.id IS '主键';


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
-- Name: ods_szdn_toll_station_ip; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_szdn_toll_station_ip (
    id bigint NOT NULL,
    toll_code character varying(64) NOT NULL,
    toll_name character varying(128) NOT NULL,
    org_code character varying(64) NOT NULL,
    ip character varying(64) NOT NULL,
    brand character varying(64)
);


--
-- Name: ods_yhgl_v_base_org; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.ods_yhgl_v_base_org (
    big_id character varying(50) NOT NULL,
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
    grade_level smallint
);


--
-- Name: TABLE ods_yhgl_v_base_org; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.ods_yhgl_v_base_org IS '机构信息';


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
-- Name: opt2_code_map; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.opt2_code_map (
    domain text NOT NULL,
    raw_value text NOT NULL,
    code smallint NOT NULL,
    note text
);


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
-- Name: opt2_id_map; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.opt2_id_map (
    table_name text NOT NULL,
    old_key text NOT NULL,
    new_big_id bigint NOT NULL,
    reason text
);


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
-- Name: qrtz_blob_triggers; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_blob_triggers (
    sched_name character varying(120) NOT NULL,
    trigger_name character varying(200) NOT NULL,
    trigger_group character varying(200) NOT NULL,
    blob_data bytea
);


--
-- Name: qrtz_calendars; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_calendars (
    sched_name character varying(120) NOT NULL,
    calendar_name character varying(200) NOT NULL,
    calendar bytea NOT NULL
);


--
-- Name: qrtz_cron_triggers; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_cron_triggers (
    sched_name character varying(120) NOT NULL,
    trigger_name character varying(200) NOT NULL,
    trigger_group character varying(200) NOT NULL,
    cron_expression character varying(200) NOT NULL,
    time_zone_id character varying(80)
);


--
-- Name: qrtz_fired_triggers; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_fired_triggers (
    sched_name character varying(120) NOT NULL,
    entry_id character varying(95) NOT NULL,
    trigger_name character varying(200) NOT NULL,
    trigger_group character varying(200) NOT NULL,
    instance_name character varying(200) NOT NULL,
    fired_time bigint NOT NULL,
    sched_time bigint NOT NULL,
    priority integer NOT NULL,
    state character varying(16) NOT NULL,
    job_name character varying(200),
    job_group character varying(200),
    is_nonconcurrent character varying(20),
    requests_recovery character varying(20)
);


--
-- Name: qrtz_job_details; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_job_details (
    sched_name character varying(120) NOT NULL,
    job_name character varying(200) NOT NULL,
    job_group character varying(200) NOT NULL,
    description character varying(250),
    job_class_name character varying(250) NOT NULL,
    is_durable character varying(50) NOT NULL,
    is_nonconcurrent character varying(50) NOT NULL,
    is_update_data character varying(50) NOT NULL,
    requests_recovery character varying(50) NOT NULL,
    job_data bytea
);


--
-- Name: qrtz_locks; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_locks (
    sched_name character varying(120) NOT NULL,
    lock_name character varying(40) NOT NULL
);


--
-- Name: qrtz_paused_trigger_grps; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_paused_trigger_grps (
    sched_name character varying(120) NOT NULL,
    trigger_group character varying(200) NOT NULL
);


--
-- Name: qrtz_scheduler_state; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_scheduler_state (
    sched_name character varying(120) NOT NULL,
    instance_name character varying(200) NOT NULL,
    last_checkin_time bigint NOT NULL,
    checkin_interval bigint NOT NULL
);


--
-- Name: qrtz_simple_triggers; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_simple_triggers (
    sched_name character varying(120) NOT NULL,
    trigger_name character varying(200) NOT NULL,
    trigger_group character varying(200) NOT NULL,
    repeat_count bigint NOT NULL,
    repeat_interval bigint NOT NULL,
    times_triggered bigint NOT NULL
);


--
-- Name: qrtz_simprop_triggers; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_simprop_triggers (
    sched_name character varying(120) NOT NULL,
    trigger_name character varying(200) NOT NULL,
    trigger_group character varying(200) NOT NULL,
    str_prop_1 character varying(512),
    str_prop_2 character varying(512),
    str_prop_3 character varying(512),
    int_prop_1 integer,
    int_prop_2 integer,
    long_prop_1 bigint,
    long_prop_2 bigint,
    dec_prop_1 numeric(13,4),
    dec_prop_2 numeric(13,4),
    bool_prop_1 character varying(2),
    bool_prop_2 character varying(2)
);


--
-- Name: qrtz_triggers; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.qrtz_triggers (
    sched_name character varying(120) NOT NULL,
    trigger_name character varying(200) NOT NULL,
    trigger_group character varying(200) NOT NULL,
    job_name character varying(200) NOT NULL,
    job_group character varying(200) NOT NULL,
    description character varying(250),
    next_fire_time bigint,
    prev_fire_time bigint,
    priority integer,
    trigger_state character varying(16) NOT NULL,
    trigger_type character varying(8) NOT NULL,
    start_time bigint NOT NULL,
    end_time bigint,
    calendar_name character varying(200),
    misfire_instr smallint,
    job_data bytea
);


--
-- Name: search_sync_checkpoint; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.search_sync_checkpoint (
    table_name character varying(64) NOT NULL,
    last_event_id character varying(64),
    last_event_time timestamp(6) without time zone,
    updated_at timestamp(6) without time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE search_sync_checkpoint; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.search_sync_checkpoint IS '同步位点：记录每张表已确认的最大事件，供 relay/回灌恢复';


--
-- Name: search_sync_dlq; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.search_sync_dlq (
    id bigint NOT NULL,
    event_id character varying(64),
    table_name character varying(64) NOT NULL,
    pk character varying(100) NOT NULL,
    op character varying(8),
    event_time timestamp(6) without time zone,
    payload text,
    error_message character varying(1000),
    retry_count integer DEFAULT 0 NOT NULL,
    resolved boolean DEFAULT false NOT NULL,
    created_at timestamp(6) without time zone DEFAULT now() NOT NULL,
    resolved_at timestamp(6) without time zone
);


--
-- Name: TABLE search_sync_dlq; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.search_sync_dlq IS 'ES 同步死信：重试耗尽后落库，支持按时间桶重放';


--
-- Name: search_sync_dlq_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.search_sync_dlq_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: search_sync_dlq_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.search_sync_dlq_id_seq OWNED BY jl_data01.search_sync_dlq.id;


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

COMMENT ON TABLE jl_data01.search_sync_outbox_legacy IS 'GaussDB->ES 同步 Outbox；与事实行同事务写入，relay 消费后置 SENT';


--
-- Name: search_sync_outbox_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.search_sync_outbox_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: search_sync_outbox_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.search_sync_outbox_id_seq OWNED BY jl_data01.search_sync_outbox_legacy.id;


--
-- Name: search_sync_reconcile; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.search_sync_reconcile (
    id bigint NOT NULL,
    table_name character varying(64) NOT NULL,
    bucket_start timestamp(6) without time zone NOT NULL,
    bucket_end timestamp(6) without time zone NOT NULL,
    gauss_count bigint NOT NULL,
    es_count bigint NOT NULL,
    diff_ratio numeric(10,6) NOT NULL,
    status character varying(16) NOT NULL,
    detail character varying(500),
    created_at timestamp(6) without time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE search_sync_reconcile; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.search_sync_reconcile IS 'GaussDB/ES 分钟桶对账结果；DRIFT 触发按桶回灌';


--
-- Name: search_sync_reconcile_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.search_sync_reconcile_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: search_sync_reconcile_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.search_sync_reconcile_id_seq OWNED BY jl_data01.search_sync_reconcile.id;


--
-- Name: sys_config; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.sys_config (
    config_id bigint NOT NULL,
    config_name character varying(100),
    config_key character varying(100),
    config_value character varying(500),
    config_type character(1),
    create_by character varying(64),
    create_time timestamp(6) without time zone,
    update_by character varying(64),
    update_time timestamp(6) without time zone,
    remark character varying(500)
);


--
-- Name: TABLE sys_config; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.sys_config IS '参数配置表';


--
-- Name: COLUMN sys_config.config_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.config_id IS '参数主键';


--
-- Name: COLUMN sys_config.config_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.config_name IS '参数名称';


--
-- Name: COLUMN sys_config.config_key; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.config_key IS '参数键名';


--
-- Name: COLUMN sys_config.config_value; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.config_value IS '参数键值';


--
-- Name: COLUMN sys_config.config_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.config_type IS '系统内置（Y是 N否）';


--
-- Name: COLUMN sys_config.create_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.create_by IS '创建者';


--
-- Name: COLUMN sys_config.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.create_time IS '创建时间';


--
-- Name: COLUMN sys_config.update_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.update_by IS '更新者';


--
-- Name: COLUMN sys_config.update_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.update_time IS '更新时间';


--
-- Name: COLUMN sys_config.remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_config.remark IS '备注';


--
-- Name: sys_config_config_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.sys_config_config_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sys_config_config_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.sys_config_config_id_seq OWNED BY jl_data01.sys_config.config_id;


--
-- Name: sys_dept; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.sys_dept (
    dept_id bigint NOT NULL,
    parent_id bigint DEFAULT 0,
    ancestors character varying(50),
    dept_name character varying(30),
    order_num integer,
    leader character varying(20),
    phone character varying(11),
    email character varying(50),
    status character(1),
    del_flag character(1) DEFAULT 0,
    create_by character varying(64),
    create_time timestamp(6) without time zone,
    update_by character varying(64),
    update_time timestamp(6) without time zone
);


--
-- Name: TABLE sys_dept; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.sys_dept IS '部门表';


--
-- Name: COLUMN sys_dept.dept_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.dept_id IS '部门id';


--
-- Name: COLUMN sys_dept.parent_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.parent_id IS '父部门id';


--
-- Name: COLUMN sys_dept.ancestors; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.ancestors IS '祖级列表';


--
-- Name: COLUMN sys_dept.dept_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.dept_name IS '部门名称';


--
-- Name: COLUMN sys_dept.order_num; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.order_num IS '显示顺序';


--
-- Name: COLUMN sys_dept.leader; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.leader IS '负责人';


--
-- Name: COLUMN sys_dept.phone; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.phone IS '联系电话';


--
-- Name: COLUMN sys_dept.email; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.email IS '邮箱';


--
-- Name: COLUMN sys_dept.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.status IS '部门状态（0正常 1停用）';


--
-- Name: COLUMN sys_dept.del_flag; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.del_flag IS '删除标志（0代表存在 2代表删除）';


--
-- Name: COLUMN sys_dept.create_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.create_by IS '创建者';


--
-- Name: COLUMN sys_dept.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.create_time IS '创建时间';


--
-- Name: COLUMN sys_dept.update_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.update_by IS '更新者';


--
-- Name: COLUMN sys_dept.update_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dept.update_time IS '更新时间';


--
-- Name: sys_dept_dept_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.sys_dept_dept_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sys_dept_dept_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.sys_dept_dept_id_seq OWNED BY jl_data01.sys_dept.dept_id;


--
-- Name: sys_dict_data; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.sys_dict_data (
    dict_code bigint NOT NULL,
    dict_sort integer,
    dict_label character varying(100),
    dict_value character varying(100),
    dict_type character varying(100),
    css_class character varying(100),
    list_class character varying(100),
    is_default character(1),
    status character(1),
    create_by character varying(64),
    create_time timestamp(6) without time zone,
    update_by character varying(64),
    update_time timestamp(6) without time zone,
    remark character varying(500)
);


--
-- Name: TABLE sys_dict_data; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.sys_dict_data IS '字典数据表';


--
-- Name: COLUMN sys_dict_data.dict_code; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.dict_code IS '字典编码';


--
-- Name: COLUMN sys_dict_data.dict_sort; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.dict_sort IS '字典排序';


--
-- Name: COLUMN sys_dict_data.dict_label; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.dict_label IS '字典标签';


--
-- Name: COLUMN sys_dict_data.dict_value; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.dict_value IS '字典键值';


--
-- Name: COLUMN sys_dict_data.dict_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.dict_type IS '字典类型';


--
-- Name: COLUMN sys_dict_data.css_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.css_class IS '样式属性（其他样式扩展）';


--
-- Name: COLUMN sys_dict_data.list_class; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.list_class IS '表格回显样式';


--
-- Name: COLUMN sys_dict_data.is_default; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.is_default IS '是否默认（Y是 N否）';


--
-- Name: COLUMN sys_dict_data.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.status IS '状态（0正常 1停用）';


--
-- Name: COLUMN sys_dict_data.create_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.create_by IS '创建者';


--
-- Name: COLUMN sys_dict_data.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.create_time IS '创建时间';


--
-- Name: COLUMN sys_dict_data.update_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.update_by IS '更新者';


--
-- Name: COLUMN sys_dict_data.update_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.update_time IS '更新时间';


--
-- Name: COLUMN sys_dict_data.remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_data.remark IS '备注';


--
-- Name: sys_dict_data_dict_code_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.sys_dict_data_dict_code_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sys_dict_data_dict_code_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.sys_dict_data_dict_code_seq OWNED BY jl_data01.sys_dict_data.dict_code;


--
-- Name: sys_dict_type; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.sys_dict_type (
    dict_id bigint NOT NULL,
    dict_name character varying(100),
    dict_type character varying(100),
    status character(1),
    create_by character varying(64),
    create_time timestamp(6) without time zone,
    update_by character varying(64),
    update_time timestamp(6) without time zone,
    remark character varying(500)
);


--
-- Name: TABLE sys_dict_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.sys_dict_type IS '字典类型表';


--
-- Name: COLUMN sys_dict_type.dict_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_type.dict_id IS '字典主键';


--
-- Name: COLUMN sys_dict_type.dict_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_type.dict_name IS '字典名称';


--
-- Name: COLUMN sys_dict_type.dict_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_type.dict_type IS '字典类型';


--
-- Name: COLUMN sys_dict_type.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_type.status IS '状态（0正常 1停用）';


--
-- Name: COLUMN sys_dict_type.create_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_type.create_by IS '创建者';


--
-- Name: COLUMN sys_dict_type.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_type.create_time IS '创建时间';


--
-- Name: COLUMN sys_dict_type.update_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_type.update_by IS '更新者';


--
-- Name: COLUMN sys_dict_type.update_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_type.update_time IS '更新时间';


--
-- Name: COLUMN sys_dict_type.remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_dict_type.remark IS '备注';


--
-- Name: sys_dict_type_dict_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.sys_dict_type_dict_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sys_dict_type_dict_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.sys_dict_type_dict_id_seq OWNED BY jl_data01.sys_dict_type.dict_id;


--
-- Name: sys_job; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.sys_job (
    job_id bigint NOT NULL,
    job_name character varying(64) NOT NULL,
    job_group character varying(64) NOT NULL,
    invoke_target character varying(500) NOT NULL,
    cron_expression character varying(255),
    misfire_policy character varying(20),
    concurrent character(1),
    status character(1),
    create_by character varying(64),
    create_time timestamp(6) without time zone,
    update_by character varying(64),
    update_time timestamp(6) without time zone,
    remark character varying(500)
);


--
-- Name: TABLE sys_job; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.sys_job IS '定时任务调度表';


--
-- Name: COLUMN sys_job.job_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.job_id IS '任务ID';


--
-- Name: COLUMN sys_job.job_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.job_name IS '任务名称';


--
-- Name: COLUMN sys_job.job_group; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.job_group IS '任务组名';


--
-- Name: COLUMN sys_job.invoke_target; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.invoke_target IS '调用目标字符串';


--
-- Name: COLUMN sys_job.cron_expression; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.cron_expression IS 'cron执行表达式';


--
-- Name: COLUMN sys_job.misfire_policy; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.misfire_policy IS '计划执行错误策略（1立即执行 2执行一次 3放弃执行）';


--
-- Name: COLUMN sys_job.concurrent; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.concurrent IS '是否并发执行（0允许 1禁止）';


--
-- Name: COLUMN sys_job.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.status IS '状态（0正常 1暂停）';


--
-- Name: COLUMN sys_job.create_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.create_by IS '创建者';


--
-- Name: COLUMN sys_job.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.create_time IS '创建时间';


--
-- Name: COLUMN sys_job.update_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.update_by IS '更新者';


--
-- Name: COLUMN sys_job.update_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.update_time IS '更新时间';


--
-- Name: COLUMN sys_job.remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job.remark IS '备注信息';


--
-- Name: sys_job_job_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.sys_job_job_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sys_job_job_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.sys_job_job_id_seq OWNED BY jl_data01.sys_job.job_id;


--
-- Name: sys_job_log; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.sys_job_log (
    job_log_id bigint NOT NULL,
    job_name character varying(64) NOT NULL,
    job_group character varying(64) NOT NULL,
    invoke_target character varying(500) NOT NULL,
    job_message character varying(500),
    status character(1),
    exception_info character varying(2000),
    create_time timestamp(6) without time zone
);


--
-- Name: TABLE sys_job_log; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.sys_job_log IS '定时任务调度日志表';


--
-- Name: COLUMN sys_job_log.job_log_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job_log.job_log_id IS '任务日志ID';


--
-- Name: COLUMN sys_job_log.job_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job_log.job_name IS '任务名称';


--
-- Name: COLUMN sys_job_log.job_group; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job_log.job_group IS '任务组名';


--
-- Name: COLUMN sys_job_log.invoke_target; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job_log.invoke_target IS '调用目标字符串';


--
-- Name: COLUMN sys_job_log.job_message; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job_log.job_message IS '日志信息';


--
-- Name: COLUMN sys_job_log.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job_log.status IS '执行状态（0正常 1失败）';


--
-- Name: COLUMN sys_job_log.exception_info; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job_log.exception_info IS '异常信息';


--
-- Name: COLUMN sys_job_log.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_job_log.create_time IS '创建时间';


--
-- Name: sys_job_log_job_log_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.sys_job_log_job_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sys_job_log_job_log_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.sys_job_log_job_log_id_seq OWNED BY jl_data01.sys_job_log.job_log_id;


--
-- Name: sys_logininfor; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.sys_logininfor (
    info_id bigint NOT NULL,
    user_name character varying(50),
    ipaddr character varying(128),
    login_location character varying(255),
    browser character varying(50),
    os character varying(50),
    status character(1),
    msg character varying(255),
    login_time timestamp(6) without time zone
);


--
-- Name: TABLE sys_logininfor; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.sys_logininfor IS '系统访问记录';


--
-- Name: COLUMN sys_logininfor.info_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_logininfor.info_id IS '访问ID';


--
-- Name: COLUMN sys_logininfor.user_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_logininfor.user_name IS '用户账号';


--
-- Name: COLUMN sys_logininfor.ipaddr; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_logininfor.ipaddr IS '登录IP地址';


--
-- Name: COLUMN sys_logininfor.login_location; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_logininfor.login_location IS '登录地点';


--
-- Name: COLUMN sys_logininfor.browser; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_logininfor.browser IS '浏览器类型';


--
-- Name: COLUMN sys_logininfor.os; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_logininfor.os IS '操作系统';


--
-- Name: COLUMN sys_logininfor.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_logininfor.status IS '登录状态（0成功 1失败）';


--
-- Name: COLUMN sys_logininfor.msg; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_logininfor.msg IS '提示消息';


--
-- Name: COLUMN sys_logininfor.login_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_logininfor.login_time IS '访问时间';


--
-- Name: sys_logininfor_info_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.sys_logininfor_info_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sys_logininfor_info_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.sys_logininfor_info_id_seq OWNED BY jl_data01.sys_logininfor.info_id;


--
-- Name: sys_menu; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.sys_menu (
    menu_id bigint NOT NULL,
    menu_name character varying(50) NOT NULL,
    parent_id bigint DEFAULT 0,
    order_num integer,
    path character varying(200),
    component character varying(255),
    query character varying(255),
    route_name character varying(50) DEFAULT ''::character varying,
    is_frame integer,
    is_cache integer DEFAULT 0,
    menu_type character(1),
    visible character(1),
    status smallint,
    perms character varying(100),
    icon character varying(100),
    create_by character varying(64),
    create_time timestamp(6) without time zone,
    update_by character varying(64),
    update_time timestamp(6) without time zone,
    remark character varying(500)
);


--
-- Name: TABLE sys_menu; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.sys_menu IS '菜单权限表';


--
-- Name: COLUMN sys_menu.menu_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.menu_id IS '菜单ID';


--
-- Name: COLUMN sys_menu.menu_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.menu_name IS '菜单名称';


--
-- Name: COLUMN sys_menu.parent_id; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.parent_id IS '父菜单ID';


--
-- Name: COLUMN sys_menu.order_num; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.order_num IS '显示顺序';


--
-- Name: COLUMN sys_menu.path; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.path IS '路由地址';


--
-- Name: COLUMN sys_menu.component; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.component IS '组件路径';


--
-- Name: COLUMN sys_menu.query; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.query IS '路由参数';


--
-- Name: COLUMN sys_menu.route_name; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.route_name IS '路由名称';


--
-- Name: COLUMN sys_menu.is_frame; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.is_frame IS '是否为外链（0是 1否）';


--
-- Name: COLUMN sys_menu.is_cache; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.is_cache IS '是否缓存（0缓存 1不缓存）';


--
-- Name: COLUMN sys_menu.menu_type; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.menu_type IS '菜单类型（M目录 C菜单 F按钮）';


--
-- Name: COLUMN sys_menu.visible; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.visible IS '菜单状态（0显示 1隐藏）';


--
-- Name: COLUMN sys_menu.status; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.status IS '菜单状态（0正常 1停用）';


--
-- Name: COLUMN sys_menu.perms; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.perms IS '权限标识';


--
-- Name: COLUMN sys_menu.icon; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.icon IS '菜单图标';


--
-- Name: COLUMN sys_menu.create_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.create_by IS '创建者';


--
-- Name: COLUMN sys_menu.create_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.create_time IS '创建时间';


--
-- Name: COLUMN sys_menu.update_by; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.update_by IS '更新者';


--
-- Name: COLUMN sys_menu.update_time; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.update_time IS '更新时间';


--
-- Name: COLUMN sys_menu.remark; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.sys_menu.remark IS '备注';


--
-- Name: sys_menu_menu_id_seq; Type: SEQUENCE; Schema: jl_data01; Owner: -
--

CREATE SEQUENCE jl_data01.sys_menu_menu_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sys_menu_menu_id_seq; Type: SEQUENCE OWNED BY; Schema: jl_data01; Owner: -
--

ALTER SEQUENCE jl_data01.sys_menu_menu_id_seq OWNED BY jl_data01.sys_menu.menu_id;


--
-- Name: v3_migration_excluded_rows; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.v3_migration_excluded_rows (
    table_name character varying(64) NOT NULL,
    pk character varying(100) NOT NULL,
    reason character varying(200) NOT NULL,
    backed_up_at timestamp(6) without time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE v3_migration_excluded_rows; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.v3_migration_excluded_rows IS 'V3 分区迁移显式排除行：不删除源数据，只阻止进入影子分区表';


--
-- Name: v3_migration_progress; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.v3_migration_progress (
    table_name character varying(64) NOT NULL,
    month_start date NOT NULL,
    rows_copied bigint DEFAULT 0 NOT NULL,
    finished_at timestamp(6) without time zone DEFAULT now()
);


--
-- Name: TABLE v3_migration_progress; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON TABLE jl_data01.v3_migration_progress IS 'V3 分区迁移进度：按月幂等记录，避免重复搬运';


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
    created_at timestamp(6) without time zone DEFAULT public.pg_systimestamp(),
    updated_at timestamp(6) without time zone DEFAULT public.pg_systimestamp(),
    latitude numeric(20,17),
    longitude numeric(20,17),
    pile_no_k character varying(200),
    pile_no character varying(200),
    remark character varying(100),
    direction public.int1
);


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
-- Name: zdata_trail_fitting; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting (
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
    cid bytea,
    version_no smallint DEFAULT 1 NOT NULL,
    updated_at timestamp(6) without time zone
)
PARTITION BY RANGE (extime);


--
-- Name: COLUMN zdata_trail_fitting.cid; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.cid IS '轨迹唯一标识 uuid（md5(plateKey|最早点sourceKey)，首次发布后冻结）';


--
-- Name: COLUMN zdata_trail_fitting.version_no; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.version_no IS '轨迹版本号：首次发布=1，补点/回填每次 +1；重放不递增';


--
-- Name: COLUMN zdata_trail_fitting.updated_at; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting.updated_at IS '当前版本写入时间（version_no 递增时更新）';


--
-- Name: zdata_trail_fitting_legacy; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_legacy (
    cid text,
    enaxlecount smallint,
    entime timestamp(6) without time zone,
    entolllaneid text,
    entollstationid text,
    entollstationname text,
    envehicleclass smallint,
    envehicleid text,
    envehicletype smallint,
    enweight integer,
    extime timestamp(6) without time zone,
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
-- Name: zdata_trail_fitting_p202508; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p202508 (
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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


--
-- Name: zdata_trail_fitting_p202509; Type: TABLE; Schema: jl_data01; Owner: -
--

CREATE TABLE jl_data01.zdata_trail_fitting_p202509 (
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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
-- Name: COLUMN zdata_trail_fitting_patch.reason; Type: COMMENT; Schema: jl_data01; Owner: -
--

COMMENT ON COLUMN jl_data01.zdata_trail_fitting_patch.reason IS 'LATE_POINT / BACKFILL；REPLAY 不产版本';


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
    cid bytea,
    version_no smallint DEFAULT 1 CONSTRAINT zdata_trail_fitting_version_no_not_null NOT NULL,
    updated_at timestamp(6) without time zone
);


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
-- Name: zdata_trail_fitting_p202508; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p202508 FOR VALUES FROM ('2025-08-01 00:00:00') TO ('2025-09-01 00:00:00');


--
-- Name: zdata_trail_fitting_p202509; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p202509 FOR VALUES FROM ('2025-09-01 00:00:00') TO ('2025-10-01 00:00:00');


--
-- Name: zdata_trail_fitting_p20251001; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251001 FOR VALUES FROM ('2025-10-01 00:00:00') TO ('2025-10-02 00:00:00');


--
-- Name: zdata_trail_fitting_p20251002; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251002 FOR VALUES FROM ('2025-10-02 00:00:00') TO ('2025-10-03 00:00:00');


--
-- Name: zdata_trail_fitting_p20251003; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251003 FOR VALUES FROM ('2025-10-03 00:00:00') TO ('2025-10-04 00:00:00');


--
-- Name: zdata_trail_fitting_p20251004; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251004 FOR VALUES FROM ('2025-10-04 00:00:00') TO ('2025-10-05 00:00:00');


--
-- Name: zdata_trail_fitting_p20251005; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251005 FOR VALUES FROM ('2025-10-05 00:00:00') TO ('2025-10-06 00:00:00');


--
-- Name: zdata_trail_fitting_p20251006; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251006 FOR VALUES FROM ('2025-10-06 00:00:00') TO ('2025-10-07 00:00:00');


--
-- Name: zdata_trail_fitting_p20251007; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251007 FOR VALUES FROM ('2025-10-07 00:00:00') TO ('2025-10-08 00:00:00');


--
-- Name: zdata_trail_fitting_p20251008; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251008 FOR VALUES FROM ('2025-10-08 00:00:00') TO ('2025-10-09 00:00:00');


--
-- Name: zdata_trail_fitting_p20251009; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251009 FOR VALUES FROM ('2025-10-09 00:00:00') TO ('2025-10-10 00:00:00');


--
-- Name: zdata_trail_fitting_p20251010; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251010 FOR VALUES FROM ('2025-10-10 00:00:00') TO ('2025-10-11 00:00:00');


--
-- Name: zdata_trail_fitting_p20251011; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251011 FOR VALUES FROM ('2025-10-11 00:00:00') TO ('2025-10-12 00:00:00');


--
-- Name: zdata_trail_fitting_p20251012; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251012 FOR VALUES FROM ('2025-10-12 00:00:00') TO ('2025-10-13 00:00:00');


--
-- Name: zdata_trail_fitting_p20251013; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251013 FOR VALUES FROM ('2025-10-13 00:00:00') TO ('2025-10-14 00:00:00');


--
-- Name: zdata_trail_fitting_p20251014; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251014 FOR VALUES FROM ('2025-10-14 00:00:00') TO ('2025-10-15 00:00:00');


--
-- Name: zdata_trail_fitting_p20251015; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251015 FOR VALUES FROM ('2025-10-15 00:00:00') TO ('2025-10-16 00:00:00');


--
-- Name: zdata_trail_fitting_p20251016; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251016 FOR VALUES FROM ('2025-10-16 00:00:00') TO ('2025-10-17 00:00:00');


--
-- Name: zdata_trail_fitting_p20251017; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251017 FOR VALUES FROM ('2025-10-17 00:00:00') TO ('2025-10-18 00:00:00');


--
-- Name: zdata_trail_fitting_p20251018; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251018 FOR VALUES FROM ('2025-10-18 00:00:00') TO ('2025-10-19 00:00:00');


--
-- Name: zdata_trail_fitting_p20251019; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251019 FOR VALUES FROM ('2025-10-19 00:00:00') TO ('2025-10-20 00:00:00');


--
-- Name: zdata_trail_fitting_p20251020; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251020 FOR VALUES FROM ('2025-10-20 00:00:00') TO ('2025-10-21 00:00:00');


--
-- Name: zdata_trail_fitting_p20251021; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251021 FOR VALUES FROM ('2025-10-21 00:00:00') TO ('2025-10-22 00:00:00');


--
-- Name: zdata_trail_fitting_p20251022; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251022 FOR VALUES FROM ('2025-10-22 00:00:00') TO ('2025-10-23 00:00:00');


--
-- Name: zdata_trail_fitting_p20251023; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251023 FOR VALUES FROM ('2025-10-23 00:00:00') TO ('2025-10-24 00:00:00');


--
-- Name: zdata_trail_fitting_p20251024; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251024 FOR VALUES FROM ('2025-10-24 00:00:00') TO ('2025-10-25 00:00:00');


--
-- Name: zdata_trail_fitting_p20251025; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251025 FOR VALUES FROM ('2025-10-25 00:00:00') TO ('2025-10-26 00:00:00');


--
-- Name: zdata_trail_fitting_p20251026; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251026 FOR VALUES FROM ('2025-10-26 00:00:00') TO ('2025-10-27 00:00:00');


--
-- Name: zdata_trail_fitting_p20251027; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251027 FOR VALUES FROM ('2025-10-27 00:00:00') TO ('2025-10-28 00:00:00');


--
-- Name: zdata_trail_fitting_p20251028; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251028 FOR VALUES FROM ('2025-10-28 00:00:00') TO ('2025-10-29 00:00:00');


--
-- Name: zdata_trail_fitting_p20251029; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251029 FOR VALUES FROM ('2025-10-29 00:00:00') TO ('2025-10-30 00:00:00');


--
-- Name: zdata_trail_fitting_p20251030; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251030 FOR VALUES FROM ('2025-10-30 00:00:00') TO ('2025-10-31 00:00:00');


--
-- Name: zdata_trail_fitting_p20251031; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251031 FOR VALUES FROM ('2025-10-31 00:00:00') TO ('2025-11-01 00:00:00');


--
-- Name: zdata_trail_fitting_p20251101; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251101 FOR VALUES FROM ('2025-11-01 00:00:00') TO ('2025-11-02 00:00:00');


--
-- Name: zdata_trail_fitting_p20251102; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251102 FOR VALUES FROM ('2025-11-02 00:00:00') TO ('2025-11-03 00:00:00');


--
-- Name: zdata_trail_fitting_p20251103; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251103 FOR VALUES FROM ('2025-11-03 00:00:00') TO ('2025-11-04 00:00:00');


--
-- Name: zdata_trail_fitting_p20251104; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251104 FOR VALUES FROM ('2025-11-04 00:00:00') TO ('2025-11-05 00:00:00');


--
-- Name: zdata_trail_fitting_p20251105; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251105 FOR VALUES FROM ('2025-11-05 00:00:00') TO ('2025-11-06 00:00:00');


--
-- Name: zdata_trail_fitting_p20251106; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251106 FOR VALUES FROM ('2025-11-06 00:00:00') TO ('2025-11-07 00:00:00');


--
-- Name: zdata_trail_fitting_p20251107; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251107 FOR VALUES FROM ('2025-11-07 00:00:00') TO ('2025-11-08 00:00:00');


--
-- Name: zdata_trail_fitting_p20251108; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251108 FOR VALUES FROM ('2025-11-08 00:00:00') TO ('2025-11-09 00:00:00');


--
-- Name: zdata_trail_fitting_p20251109; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251109 FOR VALUES FROM ('2025-11-09 00:00:00') TO ('2025-11-10 00:00:00');


--
-- Name: zdata_trail_fitting_p20251110; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251110 FOR VALUES FROM ('2025-11-10 00:00:00') TO ('2025-11-11 00:00:00');


--
-- Name: zdata_trail_fitting_p20251111; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251111 FOR VALUES FROM ('2025-11-11 00:00:00') TO ('2025-11-12 00:00:00');


--
-- Name: zdata_trail_fitting_p20251112; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251112 FOR VALUES FROM ('2025-11-12 00:00:00') TO ('2025-11-13 00:00:00');


--
-- Name: zdata_trail_fitting_p20251113; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251113 FOR VALUES FROM ('2025-11-13 00:00:00') TO ('2025-11-14 00:00:00');


--
-- Name: zdata_trail_fitting_p20251114; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251114 FOR VALUES FROM ('2025-11-14 00:00:00') TO ('2025-11-15 00:00:00');


--
-- Name: zdata_trail_fitting_p20251115; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251115 FOR VALUES FROM ('2025-11-15 00:00:00') TO ('2025-11-16 00:00:00');


--
-- Name: zdata_trail_fitting_p20251116; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251116 FOR VALUES FROM ('2025-11-16 00:00:00') TO ('2025-11-17 00:00:00');


--
-- Name: zdata_trail_fitting_p20251117; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251117 FOR VALUES FROM ('2025-11-17 00:00:00') TO ('2025-11-18 00:00:00');


--
-- Name: zdata_trail_fitting_p20251118; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251118 FOR VALUES FROM ('2025-11-18 00:00:00') TO ('2025-11-19 00:00:00');


--
-- Name: zdata_trail_fitting_p20251119; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251119 FOR VALUES FROM ('2025-11-19 00:00:00') TO ('2025-11-20 00:00:00');


--
-- Name: zdata_trail_fitting_p20251120; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251120 FOR VALUES FROM ('2025-11-20 00:00:00') TO ('2025-11-21 00:00:00');


--
-- Name: zdata_trail_fitting_p20251121; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251121 FOR VALUES FROM ('2025-11-21 00:00:00') TO ('2025-11-22 00:00:00');


--
-- Name: zdata_trail_fitting_p20251122; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251122 FOR VALUES FROM ('2025-11-22 00:00:00') TO ('2025-11-23 00:00:00');


--
-- Name: zdata_trail_fitting_p20251123; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251123 FOR VALUES FROM ('2025-11-23 00:00:00') TO ('2025-11-24 00:00:00');


--
-- Name: zdata_trail_fitting_p20251124; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251124 FOR VALUES FROM ('2025-11-24 00:00:00') TO ('2025-11-25 00:00:00');


--
-- Name: zdata_trail_fitting_p20251125; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251125 FOR VALUES FROM ('2025-11-25 00:00:00') TO ('2025-11-26 00:00:00');


--
-- Name: zdata_trail_fitting_p20251126; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251126 FOR VALUES FROM ('2025-11-26 00:00:00') TO ('2025-11-27 00:00:00');


--
-- Name: zdata_trail_fitting_p20251127; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251127 FOR VALUES FROM ('2025-11-27 00:00:00') TO ('2025-11-28 00:00:00');


--
-- Name: zdata_trail_fitting_p20251128; Type: TABLE ATTACH; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p20251128 FOR VALUES FROM ('2025-11-28 00:00:00') TO ('2025-11-29 00:00:00');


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

ALTER TABLE ONLY jl_data01.zdata_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_pdefault DEFAULT;


--
-- Name: gen_table table_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.gen_table ALTER COLUMN table_id SET DEFAULT nextval('jl_data01.gen_table_table_id_seq'::regclass);


--
-- Name: gen_table_column column_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.gen_table_column ALTER COLUMN column_id SET DEFAULT nextval('jl_data01.gen_table_column_column_id_seq'::regclass);


--
-- Name: ods_cxzt_fwqclls_legacy big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_cxzt_fwqclls_legacy ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_cxzt_fwqclls_big_id_seq'::regclass);


--
-- Name: ods_lwzxsfsj_fee_station_enter_01_legacy big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_lwzxsfsj_fee_station_enter_01_big_id_seq'::regclass);


--
-- Name: ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_big_id_seq'::regclass);


--
-- Name: ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy big_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy ALTER COLUMN big_id SET DEFAULT nextval('jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_big_id_seq'::regclass);


--
-- Name: search_sync_dlq id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.search_sync_dlq ALTER COLUMN id SET DEFAULT nextval('jl_data01.search_sync_dlq_id_seq'::regclass);


--
-- Name: search_sync_outbox_legacy id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.search_sync_outbox_legacy ALTER COLUMN id SET DEFAULT nextval('jl_data01.search_sync_outbox_id_seq'::regclass);


--
-- Name: search_sync_reconcile id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.search_sync_reconcile ALTER COLUMN id SET DEFAULT nextval('jl_data01.search_sync_reconcile_id_seq'::regclass);


--
-- Name: sys_config config_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.sys_config ALTER COLUMN config_id SET DEFAULT nextval('jl_data01.sys_config_config_id_seq'::regclass);


--
-- Name: sys_dept dept_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.sys_dept ALTER COLUMN dept_id SET DEFAULT nextval('jl_data01.sys_dept_dept_id_seq'::regclass);


--
-- Name: sys_dict_data dict_code; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.sys_dict_data ALTER COLUMN dict_code SET DEFAULT nextval('jl_data01.sys_dict_data_dict_code_seq'::regclass);


--
-- Name: sys_dict_type dict_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.sys_dict_type ALTER COLUMN dict_id SET DEFAULT nextval('jl_data01.sys_dict_type_dict_id_seq'::regclass);


--
-- Name: sys_job job_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.sys_job ALTER COLUMN job_id SET DEFAULT nextval('jl_data01.sys_job_job_id_seq'::regclass);


--
-- Name: sys_job_log job_log_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.sys_job_log ALTER COLUMN job_log_id SET DEFAULT nextval('jl_data01.sys_job_log_job_log_id_seq'::regclass);


--
-- Name: sys_logininfor info_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.sys_logininfor ALTER COLUMN info_id SET DEFAULT nextval('jl_data01.sys_logininfor_info_id_seq'::regclass);


--
-- Name: sys_menu menu_id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.sys_menu ALTER COLUMN menu_id SET DEFAULT nextval('jl_data01.sys_menu_menu_id_seq'::regclass);


--
-- Name: zdata_location_dict id; Type: DEFAULT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_location_dict ALTER COLUMN id SET DEFAULT nextval('jl_data01.zdata_location_dict_id_seq'::regclass);


--
-- Name: dim_gantry dim_gantry_gantry_code_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_gantry
    ADD CONSTRAINT dim_gantry_gantry_code_key UNIQUE (gantry_code);


--
-- Name: dim_gantry dim_gantry_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_gantry
    ADD CONSTRAINT dim_gantry_pkey PRIMARY KEY (gantry_id);


--
-- Name: dim_location dim_location_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_location
    ADD CONSTRAINT dim_location_pkey PRIMARY KEY (location_id);


--
-- Name: dim_obu dim_obu_obu_sn_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_obu
    ADD CONSTRAINT dim_obu_obu_sn_key UNIQUE (obu_sn);


--
-- Name: dim_obu dim_obu_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_obu
    ADD CONSTRAINT dim_obu_pkey PRIMARY KEY (obu_id);


--
-- Name: dim_org dim_org_org_code_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_org
    ADD CONSTRAINT dim_org_org_code_key UNIQUE (org_code);


--
-- Name: dim_org dim_org_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_org
    ADD CONSTRAINT dim_org_pkey PRIMARY KEY (org_id);


--
-- Name: dim_plate_color dim_plate_color_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_plate_color
    ADD CONSTRAINT dim_plate_color_pkey PRIMARY KEY (dict_type, code);


--
-- Name: dim_road dim_road_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_road
    ADD CONSTRAINT dim_road_pkey PRIMARY KEY (road_id);


--
-- Name: dim_road dim_road_road_code_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_road
    ADD CONSTRAINT dim_road_road_code_key UNIQUE (road_code);


--
-- Name: dim_section dim_section_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_section
    ADD CONSTRAINT dim_section_pkey PRIMARY KEY (section_id);


--
-- Name: dim_section dim_section_section_code_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_section
    ADD CONSTRAINT dim_section_section_code_key UNIQUE (section_code);


--
-- Name: dim_service_area dim_service_area_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_service_area
    ADD CONSTRAINT dim_service_area_pkey PRIMARY KEY (service_id);


--
-- Name: dim_service_area dim_service_area_service_code_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_service_area
    ADD CONSTRAINT dim_service_area_service_code_key UNIQUE (service_code);


--
-- Name: dim_toll dim_toll_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_toll
    ADD CONSTRAINT dim_toll_pkey PRIMARY KEY (toll_id);


--
-- Name: dim_toll dim_toll_toll_code_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dim_toll
    ADD CONSTRAINT dim_toll_toll_code_key UNIQUE (toll_code);


--
-- Name: dws_escape_daily dws_escape_daily_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dws_escape_daily
    ADD CONSTRAINT dws_escape_daily_pkey PRIMARY KEY (stat_date, org_id, escaped_type);


--
-- Name: dws_income_daily dws_income_daily_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dws_income_daily
    ADD CONSTRAINT dws_income_daily_pkey PRIMARY KEY (stat_date, org_id, query_type);


--
-- Name: dws_warning_section_daily dws_warning_section_daily_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.dws_warning_section_daily
    ADD CONSTRAINT dws_warning_section_daily_pkey PRIMARY KEY (stat_date, road_code, section_code);


--
-- Name: kafka_message_record kafka_message_record_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.kafka_message_record
    ADD CONSTRAINT kafka_message_record_pkey PRIMARY KEY (id);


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
-- Name: car_info pk_car_info; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.car_info
    ADD CONSTRAINT pk_car_info PRIMARY KEY (id);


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
-- Name: zdata_trail_fitting pk_opt2_trail_fitting; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting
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
    ADD CONSTRAINT "ry.ods_yhgl_v_base_org" PRIMARY KEY (big_id);


--
-- Name: search_sync_checkpoint search_sync_checkpoint_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.search_sync_checkpoint
    ADD CONSTRAINT search_sync_checkpoint_pkey PRIMARY KEY (table_name);


--
-- Name: search_sync_dlq search_sync_dlq_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.search_sync_dlq
    ADD CONSTRAINT search_sync_dlq_pkey PRIMARY KEY (id);


--
-- Name: search_sync_outbox_legacy search_sync_outbox_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.search_sync_outbox_legacy
    ADD CONSTRAINT search_sync_outbox_pkey PRIMARY KEY (id);


--
-- Name: search_sync_reconcile search_sync_reconcile_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.search_sync_reconcile
    ADD CONSTRAINT search_sync_reconcile_pkey PRIMARY KEY (id);


--
-- Name: search_sync_reconcile uk_reconcile_bucket; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.search_sync_reconcile
    ADD CONSTRAINT uk_reconcile_bucket UNIQUE (table_name, bucket_start);


--
-- Name: zdata_trail_fitting uq_opt2_trail_fitting_cid_extime; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting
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
-- Name: v3_migration_excluded_rows v3_migration_excluded_rows_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.v3_migration_excluded_rows
    ADD CONSTRAINT v3_migration_excluded_rows_pkey PRIMARY KEY (table_name, pk);


--
-- Name: v3_migration_progress v3_migration_progress_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.v3_migration_progress
    ADD CONSTRAINT v3_migration_progress_pkey PRIMARY KEY (table_name, month_start);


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
-- Name: zdata_trail_fitting_p202508 zdata_trail_fitting_p202508_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p202508
    ADD CONSTRAINT zdata_trail_fitting_p202508_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p202508 zdata_trail_fitting_p202508_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p202508
    ADD CONSTRAINT zdata_trail_fitting_p202508_pkey PRIMARY KEY (big_id, extime);


--
-- Name: zdata_trail_fitting_p202509 zdata_trail_fitting_p202509_cid_extime_key; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p202509
    ADD CONSTRAINT zdata_trail_fitting_p202509_cid_extime_key UNIQUE (cid, extime);


--
-- Name: zdata_trail_fitting_p202509 zdata_trail_fitting_p202509_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_fitting_p202509
    ADD CONSTRAINT zdata_trail_fitting_p202509_pkey PRIMARY KEY (big_id, extime);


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
-- Name: zdata_trail_unfitting zdata_trail_unfitting_pkey; Type: CONSTRAINT; Schema: jl_data01; Owner: -
--

ALTER TABLE ONLY jl_data01.zdata_trail_unfitting
    ADD CONSTRAINT zdata_trail_unfitting_pkey PRIMARY KEY (capturedate, platenumber);


--
-- Name: idx_dws_escape_org_type_date; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX idx_dws_escape_org_type_date ON jl_data01.dws_escape_daily USING btree (org_id, escaped_type, stat_date DESC);


--
-- Name: idx_dws_income_org_type_date; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX idx_dws_income_org_type_date ON jl_data01.dws_income_daily USING btree (org_id, query_type, stat_date DESC);


--
-- Name: idx_dws_warning_section_date; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX idx_dws_warning_section_date ON jl_data01.dws_warning_section_daily USING btree (section_code, stat_date DESC);


--
-- Name: idx_search_sync_dlq_unresolved; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX idx_search_sync_dlq_unresolved ON jl_data01.search_sync_dlq USING btree (resolved, created_at DESC);


--
-- Name: idx_search_sync_outbox_status_id; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX idx_search_sync_outbox_status_id ON jl_data01.search_sync_outbox_legacy USING btree (status, id);


--
-- Name: idx_search_sync_outbox_table_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX idx_search_sync_outbox_table_time ON jl_data01.search_sync_outbox_legacy USING btree (table_name, event_time);


--
-- Name: idx_search_sync_reconcile_status_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX idx_search_sync_reconcile_status_time ON jl_data01.search_sync_reconcile USING btree (status, bucket_start DESC);


--
-- Name: ix_dim_location_code; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_dim_location_code ON jl_data01.dim_location USING btree (location_code);


--
-- Name: ix_dim_location_name; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_dim_location_name ON jl_data01.dim_location USING btree (name);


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

CREATE INDEX ix_opt2_trail_fitting_cid ON ONLY jl_data01.zdata_trail_fitting USING btree (cid);


--
-- Name: ix_opt2_trail_fitting_plate_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_trail_fitting_plate_time ON ONLY jl_data01.zdata_trail_fitting USING btree (plate, extime);


--
-- Name: ix_opt2_trail_fitting_time; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX ix_opt2_trail_fitting_time ON ONLY jl_data01.zdata_trail_fitting USING btree (extime);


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
-- Name: zdata_trail_fitting_p202508_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p202508_cid_idx ON jl_data01.zdata_trail_fitting_p202508 USING btree (cid);


--
-- Name: zdata_trail_fitting_p202508_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p202508_extime_idx ON jl_data01.zdata_trail_fitting_p202508 USING btree (extime);


--
-- Name: zdata_trail_fitting_p202508_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p202508_plate_extime_idx ON jl_data01.zdata_trail_fitting_p202508 USING btree (plate, extime);


--
-- Name: zdata_trail_fitting_p202509_cid_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p202509_cid_idx ON jl_data01.zdata_trail_fitting_p202509 USING btree (cid);


--
-- Name: zdata_trail_fitting_p202509_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p202509_extime_idx ON jl_data01.zdata_trail_fitting_p202509 USING btree (extime);


--
-- Name: zdata_trail_fitting_p202509_plate_extime_idx; Type: INDEX; Schema: jl_data01; Owner: -
--

CREATE INDEX zdata_trail_fitting_p202509_plate_extime_idx ON jl_data01.zdata_trail_fitting_p202509 USING btree (plate, extime);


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
-- Name: zdata_trail_fitting_p202508_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p202508_cid_extime_key;


--
-- Name: zdata_trail_fitting_p202508_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p202508_cid_idx;


--
-- Name: zdata_trail_fitting_p202508_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p202508_extime_idx;


--
-- Name: zdata_trail_fitting_p202508_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p202508_pkey;


--
-- Name: zdata_trail_fitting_p202508_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p202508_plate_extime_idx;


--
-- Name: zdata_trail_fitting_p202509_cid_extime_key; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.uq_opt2_trail_fitting_cid_extime ATTACH PARTITION jl_data01.zdata_trail_fitting_p202509_cid_extime_key;


--
-- Name: zdata_trail_fitting_p202509_cid_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_cid ATTACH PARTITION jl_data01.zdata_trail_fitting_p202509_cid_idx;


--
-- Name: zdata_trail_fitting_p202509_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p202509_extime_idx;


--
-- Name: zdata_trail_fitting_p202509_pkey; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.pk_opt2_trail_fitting ATTACH PARTITION jl_data01.zdata_trail_fitting_p202509_pkey;


--
-- Name: zdata_trail_fitting_p202509_plate_extime_idx; Type: INDEX ATTACH; Schema: jl_data01; Owner: -
--

ALTER INDEX jl_data01.ix_opt2_trail_fitting_plate_time ATTACH PARTITION jl_data01.zdata_trail_fitting_p202509_plate_extime_idx;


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
-- PostgreSQL database dump complete
--



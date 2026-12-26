-- ============================================================================
-- opt2 运行时解码辅助函数（API MyBatis / JdbcTemplate 查询只读调用）
-- 执行时机：切名前影子验证可单独执行（仅引用 dim_location/dim_section/zdata_location_dict，
-- 不引用任何 *_opt2 影子表名）；切名后执行一次亦可，CREATE OR REPLACE 幂等。
-- 金额口径说明：feeRecords 主表与扩展表金额列单位均为「分」（原值整数化保留，不乘 100、不除 100）。
-- ============================================================================
SET search_path TO jl_data01;

-- 1. 有符号 int4 IP → 点分十进制 IPv4（opt2_ip2int 的精确逆函数，首段在最高字节）
CREATE OR REPLACE FUNCTION jl_data01.opt2_int2ip(p integer) RETURNS text
LANGUAGE sql IMMUTABLE STRICT AS $fn$
  SELECT (((b >> 24) & 255)::text || '.' || ((b >> 16) & 255)::text || '.' ||
          ((b >> 8) & 255)::text || '.' || (b & 255)::text)
  FROM (SELECT (p::bigint & 4294967295)::bigint AS b) x;
$fn$;

-- 2. axle_weights_bin（1 字节轴数 n + n*2 字节大端 uint16）→ axleArray JSON 数组文本
-- 注意：codec 仅保存轴重，原 axleArray 的 axleDistance/axleSpeed 未落列，这里不伪造非零值。
CREATE OR REPLACE FUNCTION jl_data01.opt2_axle_array_json(p_bin bytea) RETURNS text
LANGUAGE plpgsql IMMUTABLE STRICT AS $fn$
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
$fn$;

-- 3. codec v2 uvarint 读取（返回累计值与下一个字节偏移，偏移 0 起算）
CREATE OR REPLACE FUNCTION jl_data01.opt2_v2_uvarint(p_bin bytea, p_off integer,
                                           OUT val bigint, OUT next_off integer)
LANGUAGE plpgsql IMMUTABLE STRICT AS $fn$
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
$fn$;

-- 4. trailpoints_bin codec v2 → 标准 JSON 数组字符串（直接兼容 SysUtilServiceImpl.getTrailBoList）
-- 输出字段：captureTime / stateType(带 ZdTrails: 前缀，与 legacy 原串一致) / platenumber /
--           locationId(标准门架或收费站编码) / locationCode(zdata_location_dict.raw_code 优先) /
--           pointUuid(32hex) / sectionCode / lon / lat / direction / speed(可选)
CREATE OR REPLACE FUNCTION jl_data01.opt2_trailpoints_json(p_bin bytea, p_plate text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql STABLE AS $fn$
DECLARE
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
  pu_hex text;
  state_type text;
  loc_code text;
  loc_type int;
  loc_raw text;
  sec_code text;
  jb jsonb;
  out text[] := ARRAY[]::text[];
BEGIN
  IF p_bin IS NULL OR octet_length(p_bin) < 2 OR get_byte(p_bin, 0) <> 2 THEN
    RETURN '[]';
  END IF;
  n := get_byte(p_bin, 1);
  off := 2;
  FOR i IN 1..n LOOP
    SELECT val, next_off INTO u, off FROM jl_data01.opt2_v2_uvarint(p_bin, off);
    dt := CASE WHEN (u % 2) = 0 THEN u / 2 ELSE -((u + 1) / 2) END;
    t_ms := CASE WHEN prev_t IS NULL THEN dt ELSE prev_t + dt END;

    IF off + 16 > octet_length(p_bin) THEN
      RAISE EXCEPTION 'truncated trailpoints v2 uuid at point %', i;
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
      RAISE EXCEPTION 'truncated trailpoints v2 tail at point %', i;
    END IF;
    spd := get_byte(p_bin, off);
    packed := get_byte(p_bin, off + 1);
    off := off + 2;

    flags := (packed >> 4) & 3;
    direction := (packed >> 2) & 3;
    sidx := (packed & 3) | ((flags & 1) << 2);
    state_type := CASE sidx
      WHEN 0 THEN 'ZdTrails:FeeRecord'
      WHEN 1 THEN 'ZdTrails:GantryCapture'
      WHEN 2 THEN 'ZdTrails:StationCapture'
      WHEN 3 THEN 'ZdTrails:ProvCapture'
      WHEN 4 THEN 'ZdTrails:BorderWeighing'
      WHEN 5 THEN 'ZdTrails:ServiceAreaCapture'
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

    jb := jsonb_build_object(
      'captureTime', to_char(to_timestamp(t_ms / 1000.0) AT TIME ZONE 'Asia/Shanghai',
                            'YYYY-MM-DD"T"HH24:MI:SS.MS"+08:00"'),
      'stateType', state_type,
      'platenumber', p_plate,
      'locationId', COALESCE(loc_code, loc::text),
      'locationCode', loc_raw,
      'pointUuid', pu_hex,
      'direction', direction
    );
    IF sec_code IS NOT NULL THEN
      jb := jb || jsonb_build_object('sectionCode', sec_code);
    END IF;
    IF (flags & 2) = 0 THEN
      jb := jb || jsonb_build_object(
        'lon', to_char(lon / 1000000.0, 'FM999999990.000000'),
        'lat', to_char(lat / 1000000.0, 'FM999999990.000000'));
    END IF;
    IF spd <> 255 THEN
      jb := jb || jsonb_build_object('speed', spd);
    END IF;
    out := array_append(out, jb::text);
    prev_t := t_ms;
    prev_lon := lon;
    prev_lat := lat;
  END LOOP;
  RETURN '[' || array_to_string(out, ',') || ']';
END;
$fn$;

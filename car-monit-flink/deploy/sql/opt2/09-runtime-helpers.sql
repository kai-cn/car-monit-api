-- ============================================================================
-- 09 号：opt2 运行时解码辅助函数（API 查询只读调用，必须与数据同 schema）
-- 说明：opt2_int2ip / opt2_axle_array_json 原先只存在于 legacy jl_data01，
--       67/68 号把验收库换名为 jl_data01 后 API 报 function does not exist，
--       这里固化进迁移脚本；CREATE OR REPLACE 幂等。
--       opt2_v2_uvarint / opt2_trailpoints_json 由 05-identity-v3.sql 提供（v2+v3 双读）。
-- ============================================================================
SET search_path TO jl_data01;

-- 有符号 int4 IP → 点分十进制 IPv4（首段在最高字节）
CREATE OR REPLACE FUNCTION jl_data01.opt2_int2ip(p integer) RETURNS text
LANGUAGE sql IMMUTABLE STRICT AS $fn$
  SELECT (((b >> 24) & 255)::text || '.' || ((b >> 16) & 255)::text || '.' ||
          ((b >> 8) & 255)::text || '.' || (b & 255)::text)
  FROM (SELECT (p::bigint & 4294967295)::bigint AS b) x;
$fn$;

-- axle_weights_bin（1 字节轴数 n + n*2 字节大端 uint16）→ axleArray JSON 数组文本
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

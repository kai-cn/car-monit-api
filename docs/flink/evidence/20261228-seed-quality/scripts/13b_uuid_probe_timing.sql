\timing on
-- 预热
SELECT count(plate) FROM jl_seedcheck.cid_probe_uuid LIMIT 1;
SELECT count(plate) FROM jl_seedcheck.cid_probe_bytea LIMIT 1;
SELECT count(plate) FROM jl_seedcheck.cid_probe_bigint LIMIT 1;

-- 500 次随机点查（计数命中，非 count(*)）
SELECT count(plate) AS uuid_hits FROM (
  SELECT (SELECT plate FROM jl_seedcheck.cid_probe_uuid b WHERE b.cid =
    (lpad(to_hex(((1760000000000 - 1704067200000)::bigint + ((g * 7919) / 4096))), 12, '0') ||
     '7' || lpad(to_hex((g * 7919) % 4096), 3, '0') ||
     '8' || lpad(to_hex(((g * 7919) * 2654435761) % (1 << 60)), 15, '0'))::uuid)
  FROM generate_series(1, 500) g
) s;
SELECT count(plate) AS bytea_hits FROM (
  SELECT (SELECT plate FROM jl_seedcheck.cid_probe_bytea b WHERE b.cid = decode(md5((g * 7919)::text), 'hex'))
  FROM generate_series(1, 500) g
) s;
SELECT count(plate) AS bigint_hits FROM (
  SELECT (SELECT plate FROM jl_seedcheck.cid_probe_bigint b WHERE b.cid = (((1760000000000 - 1704067200000)::bigint + ((g * 7919) / 4096)) << 22) | ((((g * 7919) / 4096) % 1024) << 12) | ((g * 7919) % 4096))
  FROM generate_series(1, 500) g
) s;

-- 区间扫描：连续 4096 个 UUIDv7（同一毫秒）vs 随机 md5 的等价区间
SELECT count(*) AS uuidv7_range FROM jl_seedcheck.cid_probe_uuid
 WHERE cid >= '07300000000070000000000000000000'::uuid
   AND cid <  '07300000000080000000000000000000'::uuid;
SELECT count(*) AS bytea_range FROM jl_seedcheck.cid_probe_bytea
 WHERE cid >= decode('00000000000000000000000000000000','hex')
   AND cid <  decode('00000000000010000000000000000000','hex');
\timing off

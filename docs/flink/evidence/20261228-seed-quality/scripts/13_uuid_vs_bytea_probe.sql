-- 实测：uuid(UUIDv7 有序) vs bytea(16, md5 随机) vs bigint(雪花) 的存储/索引/点查/区间扫描
-- 200 万行，同一 extime 分布；只保留 cid+extime+plate，突出索引差异
DROP TABLE IF EXISTS jl_seedcheck.cid_probe_uuid;
CREATE TABLE jl_seedcheck.cid_probe_uuid (
  cid uuid NOT NULL, extime timestamp(6) NOT NULL, plate varchar(16)
);
-- 用前 48bit 毫秒时间 + 版本号7 + 12bit 序列 + 62bit 随机模拟 UUIDv7（与事件时间同序）
INSERT INTO jl_seedcheck.cid_probe_uuid
SELECT (lpad(to_hex(((1760000000000 - 1704067200000)::bigint + (i / 4096))), 12, '0') ||
        '7' || lpad(to_hex(i % 4096), 3, '0') ||
        '8' || lpad(to_hex((i * 2654435761) % (1 << 60)), 15, '0'))::uuid,
       timestamp '2025-10-01 00:00:00' + (i % 2592000) * interval '1 second',
       '赣A' || lpad((i % 100000)::text, 5, '0')
FROM generate_series(0, 1999999) AS i;
CREATE UNIQUE INDEX cid_probe_uuid_uq ON jl_seedcheck.cid_probe_uuid (cid);
CREATE INDEX cid_probe_uuid_uq_ext ON jl_seedcheck.cid_probe_uuid (cid, extime);
VACUUM ANALYZE jl_seedcheck.cid_probe_uuid;

SELECT 'bytea(md5)' AS kind,
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bytea')) AS heap,
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bytea_uq')) AS idx_uq,
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bytea_uq_ext')) AS idx_uq_ext,
       pg_size_pretty(pg_total_relation_size('jl_seedcheck.cid_probe_bytea')) AS total
UNION ALL
SELECT 'uuid(UUIDv7)',
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_uuid')),
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_uuid_uq')),
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_uuid_uq_ext')),
       pg_size_pretty(pg_total_relation_size('jl_seedcheck.cid_probe_uuid'))
UNION ALL
SELECT 'bigint(雪花)',
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bigint')),
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bigint_uq')),
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bigint_uq_ext')),
       pg_size_pretty(pg_total_relation_size('jl_seedcheck.cid_probe_bigint'));

\timing on
-- 500 次随机点查
SELECT count(*) FROM (
  SELECT (SELECT plate FROM jl_seedcheck.cid_probe_uuid b WHERE b.cid =
    (lpad(to_hex(((1760000000000 - 1704067200000)::bigint + ((g * 7919) / 4096))), 12, '0') ||
     '7' || lpad(to_hex((g * 7919) % 4096), 3, '0') ||
     '8' || lpad(to_hex(((g * 7919) * 2654435761) % (1 << 60)), 15, '0'))::uuid)
  FROM generate_series(1, 500) g
) s;
SELECT count(*) FROM (
  SELECT (SELECT plate FROM jl_seedcheck.cid_probe_bytea b WHERE b.cid = decode(md5((g * 7919)::text), 'hex'))
  FROM generate_series(1, 500) g
) s;
SELECT count(*) FROM (
  SELECT (SELECT plate FROM jl_seedcheck.cid_probe_bigint b WHERE b.cid = (((1760000000000 - 1704067200000)::bigint + ((g * 7919) / 4096)) << 22) | ((((g * 7919) / 4096) % 1024) << 12) | ((g * 7919) % 4096))
  FROM generate_series(1, 500) g
) s;
-- 范围扫描（按 cid 前缀 = 同一毫秒 4096 个 uuid；模拟 UUIDv7 局部性收益）
SELECT count(*) FROM jl_seedcheck.cid_probe_uuid
 WHERE cid >= '0730000000007000'::uuid AND cid < '0730000000008000'::uuid;
\timing off

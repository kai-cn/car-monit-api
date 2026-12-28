-- 实测：cid 用 bytea(16)（md5 现状） vs bigint(8)（雪花）的存储与点查代价
-- 200 万行、同一 extime 分布；表结构只保留 cid + extime + 一个载荷列，突出索引差异
DROP TABLE IF EXISTS jl_seedcheck.cid_probe_bytea;
DROP TABLE IF EXISTS jl_seedcheck.cid_probe_bigint;

CREATE TABLE jl_seedcheck.cid_probe_bytea (
  cid bytea NOT NULL,
  extime timestamp(6) NOT NULL,
  plate varchar(16)
);
CREATE TABLE jl_seedcheck.cid_probe_bigint (
  cid bigint NOT NULL,
  extime timestamp(6) NOT NULL,
  plate varchar(16)
);

-- 雪花形态：2024 epoch 的 41 位毫秒 + 10 位 worker + 12 位序列，按行号单调
INSERT INTO jl_seedcheck.cid_probe_bigint
SELECT (((1760000000000 - 1704067200000)::bigint + (i / 4096)) << 22)
       | (((i / 4096) % 1024) << 12)
       | (i % 4096),
       timestamp '2025-10-01 00:00:00' + (i % 2592000) * interval '1 second',
       '赣A' || lpad((i % 100000)::text, 5, '0')
FROM generate_series(0, 1999999) AS i;

INSERT INTO jl_seedcheck.cid_probe_bytea
SELECT decode(md5(i::text), 'hex'),
       timestamp '2025-10-01 00:00:00' + (i % 2592000) * interval '1 second',
       '赣A' || lpad((i % 100000)::text, 5, '0')
FROM generate_series(0, 1999999) AS i;

CREATE UNIQUE INDEX cid_probe_bytea_uq ON jl_seedcheck.cid_probe_bytea (cid);
CREATE INDEX cid_probe_bytea_uq_ext ON jl_seedcheck.cid_probe_bytea (cid, extime);
CREATE UNIQUE INDEX cid_probe_bigint_uq ON jl_seedcheck.cid_probe_bigint (cid);
CREATE INDEX cid_probe_bigint_uq_ext ON jl_seedcheck.cid_probe_bigint (cid, extime);
VACUUM ANALYZE jl_seedcheck.cid_probe_bytea;
VACUUM ANALYZE jl_seedcheck.cid_probe_bigint;

SELECT 'bytea' AS kind,
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bytea')) AS heap,
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bytea_uq')) AS idx_uq,
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bytea_uq_ext')) AS idx_uq_ext,
       pg_size_pretty(pg_total_relation_size('jl_seedcheck.cid_probe_bytea')) AS total
UNION ALL
SELECT 'bigint',
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bigint')),
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bigint_uq')),
       pg_size_pretty(pg_relation_size('jl_seedcheck.cid_probe_bigint_uq_ext')),
       pg_size_pretty(pg_total_relation_size('jl_seedcheck.cid_probe_bigint'));

-- 点查：按 cid 取一行（各 500 次随机点查，取平均）
\timing on
SELECT count(*) FROM (
  SELECT (SELECT plate FROM jl_seedcheck.cid_probe_bytea b WHERE b.cid = decode(md5((g * 7919)::text), 'hex'))
  FROM generate_series(1, 500) g
) s;
SELECT count(*) FROM (
  SELECT (SELECT plate FROM jl_seedcheck.cid_probe_bigint b WHERE b.cid = (((1760000000000 - 1704067200000)::bigint + ((g * 7919) / 4096)) << 22) | ((((g * 7919) / 4096) % 1024) << 12) | ((g * 7919) % 4096))
  FROM generate_series(1, 500) g
) s;
\timing off

-- 分区父表 COPY 退化微基准：行级路由 vs 直写
-- 目的：解释「向分区父表 COPY」为何从 30 万行/s 掉到 1.8 万行/s
\set ON_ERROR_STOP off
\pset pager off
DROP SCHEMA IF EXISTS probe8 CASCADE;
CREATE SCHEMA probe8;

-- 20 万行样本：一半落在 2026-11（冷区），一半落在 2026-12（热区）
COPY (
  SELECT 'id' || g AS id,
         (CASE WHEN g % 2 = 0 THEN '2026-11-15 00:00:00+08' ELSE '2026-12-10 00:00:00+08' END)::timestamptz AS ts,
         repeat('x', 60) AS pad
  FROM generate_series(1, 200000) g
) TO '/tmp/part-200k.csv' WITH (FORMAT csv);

\echo '===== C0 基准：普通 heap 表（无分区） ====='
CREATE TABLE probe8.t_plain (id text, ts timestamptz, pad text);
\echo '-- rep1'; \timing on
COPY probe8.t_plain FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off
TRUNCATE probe8.t_plain;
\echo '-- rep2'; \timing on
COPY probe8.t_plain FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off
TRUNCATE probe8.t_plain;
\echo '-- rep3'; \timing on
COPY probe8.t_plain FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off

\echo '===== C1 分区父表，唯一分区是 heap（纯路由开销） ====='
CREATE TABLE probe8.t_part (id text, ts timestamptz, pad text) PARTITION BY RANGE (ts);
CREATE TABLE probe8.t_part_all PARTITION OF probe8.t_part FOR VALUES FROM ('2000-01-01') TO ('2030-01-01');
\echo '-- rep1'; \timing on
COPY probe8.t_part FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off
TRUNCATE probe8.t_part;
\echo '-- rep2'; \timing on
COPY probe8.t_part FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off
TRUNCATE probe8.t_part;
\echo '-- rep3'; \timing on
COPY probe8.t_part FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off

\echo '===== C2 分区父表，冷区 columnar + 热区 heap（生产形态） ====='
CREATE TABLE probe8.t_hotcold (id text, ts timestamptz, pad text) PARTITION BY RANGE (ts);
CREATE TABLE probe8.t_hotcold_hist PARTITION OF probe8.t_hotcold FOR VALUES FROM ('2000-01-01') TO ('2026-12-01') USING columnar;
CREATE TABLE probe8.t_hotcold_hot  PARTITION OF probe8.t_hotcold FOR VALUES FROM ('2026-12-01') TO ('2030-01-01');
\echo '-- rep1'; \timing on
COPY probe8.t_hotcold FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off
TRUNCATE probe8.t_hotcold;
\echo '-- rep2'; \timing on
COPY probe8.t_hotcold FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off
TRUNCATE probe8.t_hotcold;
\echo '-- rep3'; \timing on
COPY probe8.t_hotcold FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off

\echo '===== C3 对照：直接 COPY 进 columnar 表（不经路由） ====='
CREATE TABLE probe8.t_col (id text, ts timestamptz, pad text) USING columnar;
\echo '-- rep1'; \timing on
COPY probe8.t_col FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off
TRUNCATE probe8.t_col;
\echo '-- rep2'; \timing on
COPY probe8.t_col FROM '/tmp/part-200k.csv' WITH (FORMAT csv);
\timing off

\echo '===== C4 行数核对 ====='
SELECT 't_plain' AS 表, count(*) FROM probe8.t_plain
UNION ALL SELECT 't_part', count(*) FROM probe8.t_part
UNION ALL SELECT 't_hotcold', count(*) FROM probe8.t_hotcold
UNION ALL SELECT 't_col', count(*) FROM probe8.t_col;
SELECT tableoid::regclass AS 分区, count(*) FROM probe8.t_hotcold GROUP BY 1 ORDER BY 1;

-- BRIN 在 1 亿行 heap 表上的查询 A/B（同表、同数据，只差一个索引）
--
-- 为什么不能直接用 bench-100000000-brin.csv 的 Q1 数字当"BRIN 的收益"：
-- 那张表只有 BRIN、没有别的索引，而 Q1 的单日过滤命中了 86% 的行——
-- 规划器选的是 Parallel Seq Scan，BRIN 根本没被用上。
-- 所以必须做"有 BRIN / 无 BRIN"的同表对照，并且**记录执行计划**，
-- 否则测到的是缓存状态，不是索引效果。
--
-- 选择性三档：86%（单日，数据只覆盖 1.16 天）/ 14%（第二天）/ 3.6%（一小时）。
-- 只有后两档才可能让规划器考虑 BRIN——这也正是结论的一部分。

\timing on
SET max_parallel_workers_per_gather = 4;

\echo '=== Q1 单日聚合（86% 选择性，2026-11-01） ==='
SELECT facility_id, count(*), sum(speed_kph) FROM bench_heap.fact_capture
 WHERE business_date = DATE '2026-11-01' GROUP BY 1;

\echo '=== Q1n 次日聚合（14% 选择性，2026-11-02） ==='
SELECT facility_id, count(*), sum(speed_kph) FROM bench_heap.fact_capture
 WHERE business_date = DATE '2026-11-02' GROUP BY 1;

\echo '=== Q1h 一小时窗口（3.6% 选择性，11-01 10:00-11:00） ==='
SELECT facility_id, count(*), sum(speed_kph) FROM bench_heap.fact_capture
 WHERE event_time >= TIMESTAMPTZ '2026-11-01 10:00:00+08'
   AND event_time <  TIMESTAMPTZ '2026-11-01 11:00:00+08' GROUP BY 1;

\echo '=== Q3 点查（无 event_id 索引，两侧都应 seq scan） ==='
SELECT event_id, speed_kph FROM bench_heap.fact_capture
 WHERE event_id = 'HG' || lpad((100000000/2)::text, 22, '0');

\echo '=== 计划：Q1n（看是否走 Bitmap Index Scan on idx_bench_heap_date_brin） ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT facility_id, count(*), sum(speed_kph) FROM bench_heap.fact_capture
 WHERE business_date = DATE '2026-11-02' GROUP BY 1;

\echo '=== 计划：Q1h ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT facility_id, count(*), sum(speed_kph) FROM bench_heap.fact_capture
 WHERE event_time >= TIMESTAMPTZ '2026-11-01 10:00:00+08'
   AND event_time <  TIMESTAMPTZ '2026-11-01 11:00:00+08' GROUP BY 1;

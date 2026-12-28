-- 实测：仓库生产口径（extime 月分区）下的裁剪与删除窗口；并对比 entime 月分区
DROP TABLE IF EXISTS jl_seedcheck.trail_month_extime;
CREATE TABLE jl_seedcheck.trail_month_extime (LIKE jl_data01.zdata_trail_fitting INCLUDING DEFAULTS) PARTITION BY RANGE (extime);
CREATE TABLE jl_seedcheck.trail_month_extime_p202509 PARTITION OF jl_seedcheck.trail_month_extime
  FOR VALUES FROM ('2025-09-01') TO ('2025-10-01');
CREATE TABLE jl_seedcheck.trail_month_extime_p202510 PARTITION OF jl_seedcheck.trail_month_extime
  FOR VALUES FROM ('2025-10-01') TO ('2025-11-01');
CREATE TABLE jl_seedcheck.trail_month_extime_p202511 PARTITION OF jl_seedcheck.trail_month_extime
  FOR VALUES FROM ('2025-11-01') TO ('2025-12-01');
CREATE TABLE jl_seedcheck.trail_month_extime_pdefault PARTITION OF jl_seedcheck.trail_month_extime DEFAULT;
INSERT INTO jl_seedcheck.trail_month_extime (big_id, extime, entime, cid, plate, trailpoints_bin)
SELECT i, timestamp '2025-09-01' + (i % 90) * interval '1 day' + interval '10 hours',
       timestamp '2025-09-01' + (i % 90) * interval '1 day' + interval '9 hours',
       decode(md5(i::text),'hex'), '赣A' || lpad((i%1000)::text,4,'0'), decode(md5('p'||i),'hex')
FROM generate_series(1, 90000) i;
ANALYZE jl_seedcheck.trail_month_extime;

DROP TABLE IF EXISTS jl_seedcheck.trail_month_entime;
CREATE TABLE jl_seedcheck.trail_month_entime (LIKE jl_data01.zdata_trail_fitting INCLUDING DEFAULTS) PARTITION BY RANGE (entime);
CREATE TABLE jl_seedcheck.trail_month_entime_p202509 PARTITION OF jl_seedcheck.trail_month_entime
  FOR VALUES FROM ('2025-09-01') TO ('2025-10-01');
CREATE TABLE jl_seedcheck.trail_month_entime_p202510 PARTITION OF jl_seedcheck.trail_month_entime
  FOR VALUES FROM ('2025-10-01') TO ('2025-11-01');
CREATE TABLE jl_seedcheck.trail_month_entime_p202511 PARTITION OF jl_seedcheck.trail_month_entime
  FOR VALUES FROM ('2025-11-01') TO ('2025-12-01');
CREATE TABLE jl_seedcheck.trail_month_entime_pdefault PARTITION OF jl_seedcheck.trail_month_entime DEFAULT;
INSERT INTO jl_seedcheck.trail_month_entime SELECT * FROM jl_seedcheck.trail_month_extime;
ANALYZE jl_seedcheck.trail_month_entime;

\echo '== extime 月分区：1 天 extime 查询 =='
EXPLAIN (COSTS OFF) SELECT * FROM jl_seedcheck.trail_month_extime
 WHERE extime >= '2025-10-10' AND extime < '2025-10-11';
\echo '== extime 月分区：1 天 entime 查询（无裁剪）=='
EXPLAIN (COSTS OFF) SELECT * FROM jl_seedcheck.trail_month_extime
 WHERE entime >= '2025-10-10' AND entime < '2025-10-11';
\echo '== extime 月分区：当前 DELETE 窗口（dayStart ±8d / +9d，3 天触达）=='
EXPLAIN (COSTS OFF) DELETE FROM jl_seedcheck.trail_month_extime
 WHERE cid = decode(md5('x'),'hex') AND extime >= '2025-10-07' AND extime < '2025-10-13';
\echo '== entime 月分区：按 entime 删同 cid（仅 1 分区）=='
EXPLAIN (COSTS OFF) DELETE FROM jl_seedcheck.trail_month_entime
 WHERE cid = decode(md5('x'),'hex') AND entime = '2025-10-10 09:00:00';
\echo '== entime 月分区：extime 1 天查询改写 entime∈[T1-7d,T2]（裁剪 1~2 分区）=='
EXPLAIN (COSTS OFF) SELECT * FROM jl_seedcheck.trail_month_entime
 WHERE entime >= '2025-10-03' AND entime < '2025-10-11'
   AND extime >= '2025-10-10' AND extime < '2025-10-11';

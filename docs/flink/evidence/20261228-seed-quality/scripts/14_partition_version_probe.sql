-- 实测：分区键 extime vs entime 裁剪、cid 删除窗口分区数、起止时间漂移、版本表容量估算
\echo '== 当前分区粒度（extime 日分区）=='
SELECT count(*) AS daily_partitions, min(relname), max(relname)
FROM pg_class WHERE relispartition AND relkind='r' AND relname LIKE 'zdata_trail_fitting_p%';

\echo '== 1 天 extime 条件：裁剪到 1 个分区 =='
EXPLAIN (COSTS OFF) SELECT * FROM jl_data01.zdata_trail_fitting
 WHERE extime >= '2025-10-10' AND extime < '2025-10-11';

\echo '== 1 天 entime 条件：无法裁剪，扫描全部日分区 =='
EXPLAIN (COSTS OFF) SELECT * FROM jl_data01.zdata_trail_fitting
 WHERE entime >= '2025-10-10' AND entime < '2025-10-11';

\echo '== cid 删除窗口（3 天）触及的分区数 =='
EXPLAIN (COSTS OFF) DELETE FROM jl_data01.zdata_trail_fitting
 WHERE cid = decode(md5('x'),'hex') AND extime >= '2025-10-10' AND extime < '2025-10-13';

\echo '== v2 轨迹 extime-entime 漂移 =='
WITH d AS (SELECT extime, entime, extime-entime AS lag FROM jl_data01.zdata_trail_fitting WHERE entime IS NOT NULL)
SELECT count(*) rows, min(lag) min_lag, max(lag) max_lag,
       count(*) FILTER (WHERE lag >= interval '1 day') ge_1d,
       count(*) FILTER (WHERE lag >= interval '7 day') ge_7d,
       count(*) FILTER (WHERE date_trunc('month',extime) <> date_trunc('month',entime)) cross_month
FROM d;

\echo '== v1 轨迹 exit_time-enter_time 漂移 =='
WITH d AS (SELECT enter_time, exit_time, exit_time-enter_time AS lag FROM jl_data01.zdata_trail_tracks
           WHERE enter_time IS NOT NULL AND exit_time IS NOT NULL)
SELECT count(*) rows, min(lag), max(lag),
       count(*) FILTER (WHERE lag >= interval '1 day') ge_1d,
       count(*) FILTER (WHERE lag >= interval '7 day') ge_7d,
       count(*) FILTER (WHERE date_trunc('month',exit_time) <> date_trunc('month',enter_time)) cross_month
FROM d;

\echo '== 轨迹点集合字节大小（seed codec v2 / legacy JSON / outbox）=='
SELECT count(*) rows, round(avg(octet_length(trailpoints_bin))) avg_bin,
       round(max(octet_length(trailpoints_bin))) max_bin
FROM jl_seedcheck.zdata_trail_fitting;
SELECT count(*) rows, round(avg(octet_length(trailpoints::text))) avg_json
FROM jl_data01.zdata_trail_fitting_legacy;
SELECT count(*) rows, pg_size_pretty(sum(octet_length(payload))) payload_size
FROM jl_data01.search_sync_outbox;

\echo '== 2 亿流水时间跨度与日均量 =='
SELECT min(transtime), max(transtime), count(*) / 90 AS rows_per_day
FROM jl_data01.ods_lwzxsfsj_fee_records_01;

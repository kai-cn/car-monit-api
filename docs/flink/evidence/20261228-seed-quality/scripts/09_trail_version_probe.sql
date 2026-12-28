-- 实测：zdata_trail_fitting 的「版本管理」现状
-- 复刻 TrailFittingJdbcSink.prepareStatements 的写入语义：
--   DELETE FROM zdata_trail_fitting WHERE cid = ? AND extime >= ? AND extime < ?   （窗口 extime±3d）
--   INSERT INTO zdata_trail_fitting (...) VALUES (...)
DROP TABLE IF EXISTS jl_seedcheck.trail_version_probe;
CREATE TABLE jl_seedcheck.trail_version_probe (LIKE jl_seedcheck.zdata_trail_fitting INCLUDING ALL);
ALTER TABLE jl_seedcheck.trail_version_probe DROP CONSTRAINT IF EXISTS zdata_trail_fitting_cid_extime_key;

-- 1) 在途版本：同一 cid 先落一行（extime=最后一点时间 2025-11-01 10:00）
INSERT INTO jl_seedcheck.trail_version_probe (big_id, extime, entime, trail_type, point_count, plate, cid)
VALUES (900000000000000001, '2025-11-01 10:00:00', '2025-11-01 09:00:00', 0, 2, '赣A12345', decode(md5('probe-cid'),'hex'));

-- 2) 出口到达后的「同一版本」覆盖（extime 仍在 ±3d 窗口内）
DELETE FROM jl_seedcheck.trail_version_probe
 WHERE cid = decode(md5('probe-cid'),'hex')
   AND extime >= '2025-11-01 10:00:00'::timestamp - interval '3 day'
   AND extime <  '2025-11-01 10:00:00'::timestamp + interval '3 day';
INSERT INTO jl_seedcheck.trail_version_probe (big_id, extime, entime, trail_type, point_count, plate, cid)
VALUES (900000000000000002, '2025-11-01 10:05:00', '2025-11-01 09:00:00', 1, 9, '赣A12345', decode(md5('probe-cid'),'hex'));
SELECT '覆盖窗口内更新' AS step, count(*) AS rows, count(DISTINCT cid) AS cids,
       min(extime) AS first_extime, max(extime) AS last_extime, min(point_count) AS pc
FROM jl_seedcheck.trail_version_probe;

-- 3) 长在途/迟到：extime 漂移超过 3 天（例如 2025-11-10 才补到出口）
DELETE FROM jl_seedcheck.trail_version_probe
 WHERE cid = decode(md5('probe-cid'),'hex')
   AND extime >= '2025-11-10 10:00:00'::timestamp - interval '3 day'
   AND extime <  '2025-11-10 10:00:00'::timestamp + interval '3 day';
INSERT INTO jl_seedcheck.trail_version_probe (big_id, extime, entime, trail_type, point_count, plate, cid)
VALUES (900000000000000003, '2025-11-10 10:00:00', '2025-11-01 09:00:00', 1, 12, '赣A12345', decode(md5('probe-cid'),'hex'));
SELECT '窗口外更新(漂移9天)' AS step, count(*) AS rows, count(DISTINCT cid) AS cids,
       string_agg(extime::text || '/' || point_count, ' , ' ORDER BY extime) AS versions
FROM jl_seedcheck.trail_version_probe;

-- 4) 表上是否存在版本号/更新时间列
SELECT count(*) AS version_columns
FROM information_schema.columns
WHERE table_schema='jl_seedcheck' AND table_name='zdata_trail_fitting'
  AND (column_name ILIKE '%ver%' OR column_name ILIKE '%update%' OR column_name ILIKE '%revision%');

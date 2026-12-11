-- 对抗性验证：列存分区在 PG18 + citus 14.2 上的边界行为
\set ON_ERROR_STOP off
\echo '=== A1 直接 INSERT 到列存历史分区 ==='
INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode (big_id, snapshottime, gantrycode, platenumber)
VALUES (9000001, '2026-11-02 00:00:00+08', 'GX', '京B00001');

\echo '=== A2 父表 DELETE 命中列存分区 ==='
DELETE FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE big_id = 9000001;

\echo '=== A3 父表 UPDATE 命中列存分区 ==='
UPDATE jl_data01.ods_rt_szdn_snapshot_flow_addcode SET platenumber='京B00002' WHERE big_id = 2;

\echo '=== A4 父表 UPSERT（冲突行在 heap 热分区） ==='
INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode (big_id, snapshottime, gantrycode, platenumber)
VALUES (9000002, '2026-12-05 00:00:00+08', 'GH', '京C00001')
ON CONFLICT (big_id) DO UPDATE SET platenumber = EXCLUDED.platenumber;

\echo '=== A5 同一条 UPSERT 再执行一次（走更新分支） ==='
INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode (big_id, snapshottime, gantrycode, platenumber)
VALUES (9000002, '2026-12-05 00:00:00+08', 'GH', '京C00003')
ON CONFLICT (big_id) DO UPDATE SET platenumber = EXCLUDED.platenumber;

\echo '=== A6 时间越界写入（应落 _p_max） ==='
INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode (big_id, snapshottime, gantrycode)
VALUES (9000003, '2027-03-01 00:00:00+08', 'GM');

\echo '=== A7 列存分区上建索引 ==='
CREATE INDEX ON jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist (gantrycode);

\echo '=== A8 列存分区上建唯一索引 ==='
CREATE UNIQUE INDEX ON jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist (big_id);

\echo '=== A9 VACUUM 列存分区 ==='
VACUUM jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist;

\echo '=== A10 TRUNCATE 列存分区 ==='
BEGIN; TRUNCATE jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist; ROLLBACK;

\echo '=== A11 ATTACH 一张独立列存表作为新分区（零拷贝挂载历史） ==='
CREATE TABLE jl_data01.tmp_hist_like (LIKE jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist) USING columnar;
INSERT INTO jl_data01.tmp_hist_like (big_id, snapshottime) VALUES (9100001, '2026-10-01 00:00:00+08');
ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode ATTACH PARTITION jl_data01.tmp_hist_like FOR VALUES FROM ('2026-10-01') TO ('2026-11-01');

\echo '=== A12 分区边界重叠的 ATTACH（应失败） ==='
CREATE TABLE jl_data01.tmp_hist_dup (LIKE jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist) USING columnar;
ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode ATTACH PARTITION jl_data01.tmp_hist_dup FOR VALUES FROM ('2026-10-15') TO ('2026-11-15');

\echo '=== A13 列存分区上的 count(*) 走分区裁剪 ==='
EXPLAIN (COSTS OFF) SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE snapshottime < '2026-10-15';

\echo '=== A14 分区布局最终状态 ==='
SELECT c.relname, a.amname, pg_size_pretty(pg_total_relation_size(c.oid)) AS size
FROM pg_class c JOIN pg_am a ON a.oid=c.relam
WHERE c.relname LIKE 'ods_rt_szdn_snapshot_flow_addcode%' AND c.relkind='r'
ORDER BY 1;

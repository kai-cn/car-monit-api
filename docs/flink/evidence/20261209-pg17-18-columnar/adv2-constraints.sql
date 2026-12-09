-- 列存约束强制力与分区写入边界（PG18 + citus 14.2）
-- 目的：确认「列存表上能建的唯一索引/主键」是否真的强制唯一
\set ON_ERROR_STOP off
\pset pager off
\timing off

\echo '===== P1 列存表：CREATE UNIQUE INDEX 是否被接受 ====='
DROP SCHEMA IF EXISTS probe7 CASCADE;
CREATE SCHEMA probe7;
CREATE TABLE probe7.u (id varchar, v text) USING columnar;
CREATE UNIQUE INDEX uq_probe7_u ON probe7.u (id);

\echo '===== P2 唯一索引是否强制唯一（插两条相同 id） ====='
INSERT INTO probe7.u VALUES ('a', 'first');
INSERT INTO probe7.u VALUES ('a', 'second');
SELECT id, count(*) AS 实际行数 FROM probe7.u WHERE id = 'a' GROUP BY id;

\echo '===== P3 列存表：建表期声明 PRIMARY KEY 是否被接受 ====='
CREATE TABLE probe7.p (id varchar PRIMARY KEY, v text) USING columnar;

\echo '===== P4 列存表：ALTER TABLE ADD PRIMARY KEY 是否被接受 ====='
ALTER TABLE probe7.u ADD CONSTRAINT pk_probe7_u PRIMARY KEY (id);

\echo '===== P5 列存表：UNIQUE 约束（非索引）是否被接受 ====='
CREATE TABLE probe7.c (id varchar UNIQUE, v text) USING columnar;

\echo '===== P6 列存表：唯一索引下重复写入的实际结果 ====='
SELECT count(*) AS 重复行数 FROM probe7.u WHERE id = 'a';

\echo '===== P7 列存表：ON CONFLICT 是否可用 ====='
INSERT INTO probe7.u VALUES ('b', '1') ON CONFLICT (id) DO UPDATE SET v = '2';

\echo '===== P8 列存表：唯一索引的查询计划是否真的走索引 ====='
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT * FROM probe7.u WHERE id = 'a';
RESET enable_seqscan;

\echo '===== P9 分区父表：DELETE / UPDATE 命中列存历史分区 ====='
DELETE FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE big_id = '2';
UPDATE jl_data01.ods_rt_szdn_snapshot_flow_addcode SET gantrycode = 'GX' WHERE big_id = '3';

\echo '===== P10 分区父表：加主键（要求所有分区都有等价唯一索引） ====='
ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode ADD CONSTRAINT pk_parent_bigid PRIMARY KEY (big_id);

\echo '===== P11 给列存历史分区补唯一索引后再加父表主键 ====='
CREATE UNIQUE INDEX IF NOT EXISTS uq_hist_bigid ON jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_hot_bigid ON jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hot (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_max_bigid ON jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_max (big_id);
ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode ADD CONSTRAINT pk_parent_bigid PRIMARY KEY (big_id);

\echo '===== P12 父表主键加上后，UPSERT 命中 heap 热区 ====='
INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode (big_id, snapshottime, gantrycode)
VALUES ('9100002', '2026-12-05 00:00:00+08', 'GH') ON CONFLICT (big_id) DO UPDATE SET gantrycode = 'GH2';
INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode (big_id, snapshottime, gantrycode)
VALUES ('9100002', '2026-12-05 00:00:00+08', 'GH') ON CONFLICT (big_id) DO UPDATE SET gantrycode = 'GH3';
SELECT big_id, gantrycode FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE big_id = '9100002';

\echo '===== P13 UPSERT 命中列存历史分区（预期：不支持 / 报错） ====='
INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode (big_id, snapshottime, gantrycode)
VALUES ('5', '2026-11-05 00:00:00+08', 'GH') ON CONFLICT (big_id) DO UPDATE SET gantrycode = 'GH4';

\echo '===== P14 列存历史分区上的唯一索引是否真的唯一（父表已声明 PK） ====='
INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist (big_id, snapshottime) VALUES ('5', '2026-11-06 00:00:00+08');
INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist (big_id, snapshottime) VALUES ('5', '2026-11-07 00:00:00+08');
SELECT big_id, count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hist WHERE big_id = '5' GROUP BY 1;

\echo '===== P15 收尾：分区布局 ====='
SELECT c.relname, a.amname, c.reltuples::bigint AS 估算行数
FROM pg_class c JOIN pg_am a ON a.oid = c.relam
WHERE c.relnamespace = 'jl_data01'::regnamespace AND c.relname LIKE 'ods_rt_szdn_snapshot_flow_addcode%'
ORDER BY 1;

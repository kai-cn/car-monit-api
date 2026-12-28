-- 入口+出口站组合条件：入口/出口单列索引只能先按一站过滤再回表/排序，冷缓存下列表查询回表 5.2 万行 17s。
-- 增加 (en_station_id, ex_station_id, extime) 组合索引：两站等值 + extime 范围/倒序 LIMIT 10 一次走完。
\set ON_ERROR_STOP on
SET maintenance_work_mem = '512MB';
SET max_parallel_maintenance_workers = 2;
\timing on
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_en_ex_time
    ON jl_data01.zdata_trail_fitting (en_station_id, ex_station_id, extime);
ANALYZE jl_data01.zdata_trail_fitting;
\timing off

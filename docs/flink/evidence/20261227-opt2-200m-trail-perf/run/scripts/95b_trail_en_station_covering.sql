-- 入口+出口站组合查询（7d/90d）冷缓存首查 23.5s：入口站索引回表过滤 ex_station_id，冷缓存随机读 6.3 万页。
-- 将入口站索引改为覆盖索引 (en_station_id, extime) INCLUDE (ex_station_id)，count 与列表过滤均可走 Index Only Scan。
\set ON_ERROR_STOP on
SET maintenance_work_mem = '512MB';
SET max_parallel_maintenance_workers = 2;
\timing on
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_en_station_time;
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_en_station_time
    ON jl_data01.zdata_trail_fitting (en_station_id, extime) INCLUDE (ex_station_id);
ANALYZE jl_data01.zdata_trail_fitting;
\timing off

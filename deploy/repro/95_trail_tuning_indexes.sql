-- 2 亿 trail_fitting 查询调优新增索引（针对多条件查询：入口站/出口站/车型车种）
-- 内存约束：容器 7GB、shared_buffers 3GB；btree 并行构建 maintenance_work_mem 按 worker 分配，控制在 512MB x 2
\set ON_ERROR_STOP on
SET maintenance_work_mem = '512MB';
SET max_parallel_maintenance_workers = 2;
\timing on
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_en_station_time
    ON jl_data01.zdata_trail_fitting (en_station_id, extime);
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_ex_station_time
    ON jl_data01.zdata_trail_fitting (ex_station_id, extime);
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_class_type_time
    ON jl_data01.zdata_trail_fitting (en_vehicle_class, en_vehicle_type, extime);
ANALYZE jl_data01.zdata_trail_fitting;
\timing off

-- 4. 轨迹点解码函数 opt2_trailpoints_json 内按 standard_code 查 zdata_location_dict：
--    该表 1644 行，原无索引每次逐点 Seq Scan（~0.29ms/点），2 亿下深分页解码 1000 行耗时 2.5s。
--    加普通 btree 索引后字典查询 0.11ms，解码 1000 行 2.5s -> 0.69s。
CREATE INDEX IF NOT EXISTS ix_zdata_location_dict_standard_code
    ON jl_data01.zdata_location_dict (standard_code);
ANALYZE jl_data01.zdata_location_dict;

-- 91 的续跑段：单 worker + 512MB maintenance_work_mem（两次 OOM 后的最终参数）：trgm GIN（降内存防 OOM）+ ANALYZE + VACUUM (ANALYZE)
\set ON_ERROR_STOP on
SET maintenance_work_mem = '512MB';
SET max_parallel_maintenance_workers = 0;
\timing on
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_plate_trgm
    ON jl_data01.zdata_trail_fitting USING gin (plate gin_trgm_ops);
ANALYZE jl_data01.zdata_trail_fitting;
VACUUM (ANALYZE) jl_data01.zdata_trail_fitting;
\timing off

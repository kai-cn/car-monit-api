-- trail_fitting 2 亿造数后的索引重建（逐棵建，psql \timing 记录每棵耗时）
-- 与 65_opt2_25m_postload.sql 的 trail 段保持同一组索引，只是拆出来独立计时并调大
-- 内存参数说明：
-- 2026-12-27 首次以 2GB x 4 workers 建 trgm GIN 时，容器 7GB 内存上限下后端被 OOM kill（见 evidence oom-gin-incident.log）；
-- 第二次 768MB x 2 workers 与其他 JVM/前端编译进程并发时再次 OOM；
-- 最终以 512MB + max_parallel_maintenance_workers=0（单 worker）在 91b_trail_trgm_vacuum.sql 中成功建完 GIN。
-- 本文件保留用于完整复现 btree 段（首次执行时 SET 为 2GB x 4，耗时已记录），实际续跑请用 91b_trail_trgm_vacuum.sql。
\set ON_ERROR_STOP on
SET maintenance_work_mem = '512MB';
SET max_parallel_maintenance_workers = 0;
\timing on

-- 0. 短片段车牌模糊检索（LIKE '%xxx%'）依赖 pg_trgm 的 GIN 索引
CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- 1. 主键 (big_id, extime)：big_id 由模拟器全局序列递增生成，近似有序，建得快
ALTER TABLE jl_data01.zdata_trail_fitting
    ADD CONSTRAINT pk_opt2_trail_fitting PRIMARY KEY (big_id, extime);

-- 2. 时间索引：90d 范围扫描 / 分区裁剪后的时间过滤
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_time
    ON jl_data01.zdata_trail_fitting (extime);

-- 3. 车牌+时间：历史轨迹按车牌查询主路径
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_plate_time
    ON jl_data01.zdata_trail_fitting (plate, extime);

-- 4. cid：轨迹详情按 cid 点查
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_cid
    ON jl_data01.zdata_trail_fitting (cid);

-- 5. 唯一约束 (cid, extime)：幂等/防重（cid 是随机 md5，建索引代价最高）
ALTER TABLE jl_data01.zdata_trail_fitting
    ADD CONSTRAINT uq_opt2_trail_fitting_cid_extime UNIQUE (cid, extime);

-- 6. 短片段车牌 trgm GIN（GIN 不支持并行构建，2 亿行单独计时）
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_plate_trgm
    ON jl_data01.zdata_trail_fitting USING gin (plate gin_trgm_ops);

-- 7. 统计信息
ANALYZE jl_data01.zdata_trail_fitting;
\timing off

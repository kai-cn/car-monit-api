-- 2500 万模拟器造数后的索引重建与统计信息刷新
-- 前置：批量 COPY 期间已删除非 PK 二级索引（实测提速 40 倍：3.1k -> 127k 行/s）
\set ON_ERROR_STOP on
SET maintenance_work_mem = '1GB';
\timing on

-- 1. 门架牌识主表（PK pk_opt2_flow_gantry 已存在）
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_time
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode USING brin (snapshottime) WITH (pages_per_range = 32);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_time_btree
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_plate_time
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (plate, snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_gantry_time
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (gantry_id, snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_section_time
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (section_id, snapshottime);
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_gantry_datauuid
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (datauuid);

-- 2. 收费流水主表（PK pk_opt2_flow_fee 已存在）+ 扩展表（PK pk_opt2_fee_ext 已存在）
CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_time
    ON jl_data01.ods_lwzxsfsj_fee_records_01 (transtime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_plate_time
    ON jl_data01.ods_lwzxsfsj_fee_records_01 (plate, transtime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_gantry_time
    ON jl_data01.ods_lwzxsfsj_fee_records_01 (gantry_id, transtime);

-- 3. 拟合轨迹表（父表建索引自动下发到全部月分区）
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_trail_fitting') THEN
    ALTER TABLE jl_data01.zdata_trail_fitting
        ADD CONSTRAINT pk_opt2_trail_fitting PRIMARY KEY (big_id, extime);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_time
    ON jl_data01.zdata_trail_fitting (extime);
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_plate_time
    ON jl_data01.zdata_trail_fitting (plate, extime);
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_cid
    ON jl_data01.zdata_trail_fitting (cid);
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'uq_opt2_trail_fitting_cid_extime') THEN
    ALTER TABLE jl_data01.zdata_trail_fitting
        ADD CONSTRAINT uq_opt2_trail_fitting_cid_extime UNIQUE (cid, extime);
  END IF;
END $$;

-- 4. 统计信息刷新：新表全量插入无死元组，ANALYZE 即可满足规划器统计精度；
--    全量 VACUUM 在 94 个日分区上实测超过 2 分钟仍未完成单表扫描，故不强制 VACUUM。
ANALYZE jl_data01.ods_rt_szdn_snapshot_flow_addcode;
ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01;
ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01_ext;
ANALYZE jl_data01.zdata_trail_fitting;
\timing off

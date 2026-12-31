-- opt3 性能索引幂等补齐脚本（与当前沙箱 jl_data01 实测库对齐）
-- 说明：仅包含非分区大表的常规二级/唯一索引；zdata_trail_fitting 分区索引随父表/leaf DDL 自动继承。
-- 全部语句支持 IF NOT EXISTS 重复执行，COMMENT ON INDEX 保证索引注释完整。
SET search_path TO jl_data01;

-- 门架牌识流水表（去 dim 后直连 ODS）
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_plate_time
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode USING btree (plate, snapshottime);
COMMENT ON INDEX jl_data01.ix_opt2_flow_gantry_plate_time IS '牌识流水按车牌+过车时间查询复合索引';

CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_time
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode USING brin (snapshottime) WITH (pages_per_range='32');
COMMENT ON INDEX jl_data01.ix_opt2_flow_gantry_time IS '牌识流水过车时间 BRIN 范围索引（追加写大表省空间）';

CREATE UNIQUE INDEX IF NOT EXISTS pk_opt2_flow_gantry
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode USING btree (big_id);
COMMENT ON INDEX jl_data01.pk_opt2_flow_gantry IS '牌识流水主键唯一索引（big_id 自然键幂等写入）';

CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_gantry_datauuid
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode USING btree (datauuid);
COMMENT ON INDEX jl_data01.uq_opt2_flow_gantry_datauuid IS '牌识流水 datauuid 唯一约束（幂等去重）';

-- 门架交易流水表（去 dim 后直连 ODS）
CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_plate_time
    ON jl_data01.ods_lwzxsfsj_fee_records_01 USING btree (plate, transtime);
COMMENT ON INDEX jl_data01.ix_opt2_flow_fee_plate_time IS '交易流水按车牌+交易时间查询复合索引';

CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_time
    ON jl_data01.ods_lwzxsfsj_fee_records_01 USING btree (transtime);
COMMENT ON INDEX jl_data01.ix_opt2_flow_fee_time IS '交易流水交易时间索引';

CREATE UNIQUE INDEX IF NOT EXISTS pk_opt2_flow_fee
    ON jl_data01.ods_lwzxsfsj_fee_records_01 USING btree (big_id);
COMMENT ON INDEX jl_data01.pk_opt2_flow_fee IS '交易流水主键唯一索引（big_id 自然键幂等写入）';

CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_fee_cid
    ON jl_data01.ods_lwzxsfsj_fee_records_01 USING btree (cid) WHERE (cid IS NOT NULL);
COMMENT ON INDEX jl_data01.uq_opt2_flow_fee_cid IS '交易流水 cid 非空部分唯一索引（按车关联去重）';

-- 交易流水扩展表
CREATE UNIQUE INDEX IF NOT EXISTS pk_opt2_fee_ext
    ON jl_data01.ods_lwzxsfsj_fee_records_01_ext USING btree (big_id);
COMMENT ON INDEX jl_data01.pk_opt2_fee_ext IS '交易流水扩展表主键唯一索引';

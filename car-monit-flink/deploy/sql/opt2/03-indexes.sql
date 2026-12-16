-- ============================================================================
-- opt2（第十四轮）索引定义：时间/车牌索引一律 ASC；outbox 部分索引；weight/cxzt
-- 补时间+车牌访问路径；trail 三棵索引去 INCLUDE/去 tiebreaker。
-- ============================================================================
SET search_path TO jl_data01;

-- 门架抓拍

ALTER TABLE "ods_rt_szdn_snapshot_flow_addcode" ADD CONSTRAINT pk_opt2_flow_gantry PRIMARY KEY (big_id);
CREATE INDEX ix_opt2_flow_gantry_time ON "ods_rt_szdn_snapshot_flow_addcode" USING brin (snapshottime) WITH (pages_per_range = 32);
CREATE INDEX ix_opt2_flow_gantry_plate_time ON "ods_rt_szdn_snapshot_flow_addcode" (plate, snapshottime);

-- 省界抓拍

ALTER TABLE "ods_rt_szdn_snapshot_flow_provcapture_addcode" ADD CONSTRAINT pk_opt2_flow_prov PRIMARY KEY (big_id);
CREATE INDEX ix_opt2_flow_prov_time ON "ods_rt_szdn_snapshot_flow_provcapture_addcode" (headcapturetime);

-- 收费站抓拍

ALTER TABLE "ods_rt_szdn_snapshot_flow_stationcapture_addcode" ADD CONSTRAINT pk_opt2_flow_station PRIMARY KEY (big_id);
CREATE INDEX ix_opt2_flow_station_time ON "ods_rt_szdn_snapshot_flow_stationcapture_addcode" (snapshottime);

-- 收费流水

ALTER TABLE "ods_lwzxsfsj_fee_records_01" ADD CONSTRAINT pk_opt2_flow_fee PRIMARY KEY (big_id);
CREATE INDEX ix_opt2_flow_fee_time ON "ods_lwzxsfsj_fee_records_01" (transtime);
CREATE INDEX ix_opt2_flow_fee_plate_time ON "ods_lwzxsfsj_fee_records_01" (plate, transtime);

-- 入口站流水

ALTER TABLE "ods_lwzxsfsj_fee_station_enter_01" ADD CONSTRAINT pk_opt2_flow_enter PRIMARY KEY (big_id);
CREATE INDEX ix_opt2_flow_enter_time ON "ods_lwzxsfsj_fee_station_enter_01" (entime);

-- 出口站流水

ALTER TABLE "ods_lwzxsfsj_fee_station_exit_01" ADD CONSTRAINT pk_opt2_flow_exit PRIMARY KEY (big_id);
CREATE INDEX ix_opt2_flow_exit_time ON "ods_lwzxsfsj_fee_station_exit_01" (extime);

-- 省界称重

ALTER TABLE "ods_szdn_province_border_vehicle_weight_newstructure" ADD CONSTRAINT pk_opt2_flow_weight PRIMARY KEY (datauuid);
CREATE INDEX ix_opt2_flow_weight_plate_time ON "ods_szdn_province_border_vehicle_weight_newstructure" (plate, check_time);
CREATE INDEX ix_opt2_flow_weight_time ON "ods_szdn_province_border_vehicle_weight_newstructure" (check_time);

-- 服务区流水

ALTER TABLE "ods_cxzt_fwqclls" ADD CONSTRAINT pk_opt2_flow_cxzt PRIMARY KEY (big_id);
CREATE UNIQUE INDEX uq_opt2_flow_cxzt_datauuid ON "ods_cxzt_fwqclls" (datauuid);
CREATE INDEX ix_opt2_flow_cxzt_plate_time ON "ods_cxzt_fwqclls" (plate, crosstime);
CREATE INDEX ix_opt2_flow_cxzt_time ON "ods_cxzt_fwqclls" (crosstime);

-- 轨迹聚合表

CREATE INDEX ix_opt2_trail_fitting_time ON "zdata_trail_fitting" (extime);
CREATE INDEX ix_opt2_trail_fitting_plate_time ON "zdata_trail_fitting" (plate, extime);
CREATE INDEX ix_opt2_trail_fitting_cid ON "zdata_trail_fitting" (cid);

-- ES 同步 Outbox

ALTER TABLE "search_sync_outbox" ADD CONSTRAINT pk_opt2_sync_outbox PRIMARY KEY (id);
CREATE UNIQUE INDEX uq_opt2_sync_outbox_event_id ON "search_sync_outbox" (event_id);
CREATE INDEX ix_opt2_sync_outbox_pending ON "search_sync_outbox" (id) WHERE status = 0;

-- 原始事件归档

ALTER TABLE "ods_raw_event_archive" ADD CONSTRAINT pk_opt2_raw_archive PRIMARY KEY (event_id);
CREATE INDEX ix_opt2_raw_archive_time ON "ods_raw_event_archive" (capture_time);
CREATE INDEX ix_opt2_raw_archive_plate_time ON "ods_raw_event_archive" (plate_raw, capture_time);

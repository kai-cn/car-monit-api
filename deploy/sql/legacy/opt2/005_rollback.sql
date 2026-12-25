-- ============================================================================
-- opt2 迁移落地 005：回滚（opt2 表名退回 *_opt2，legacy_20261224 恢复原名）
-- 说明：切名后未删除任何 legacy 数据，可完整回滚；阶段 4 下线旧表前必须保留本脚本。
-- ============================================================================
SET search_path TO jl_data01;
BEGIN;

ALTER TABLE ods_rt_szdn_snapshot_flow_addcode RENAME TO ods_rt_szdn_snapshot_flow_addcode_opt2;
ALTER TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode RENAME TO ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2;
ALTER TABLE ods_rt_szdn_snapshot_flow_stationcapture_addcode RENAME TO ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2;
ALTER TABLE ods_lwzxsfsj_fee_records_01 RENAME TO ods_lwzxsfsj_fee_records_01_opt2;
ALTER TABLE ods_lwzxsfsj_fee_station_enter_01 RENAME TO ods_lwzxsfsj_fee_station_enter_01_opt2;
ALTER TABLE ods_lwzxsfsj_fee_station_exit_01 RENAME TO ods_lwzxsfsj_fee_station_exit_01_opt2;
ALTER TABLE ods_szdn_province_border_vehicle_weight_newstructure RENAME TO ods_szdn_province_border_vehicle_weight_newstructure_opt2;
ALTER TABLE ods_cxzt_fwqclls RENAME TO ods_cxzt_fwqclls_opt2;
ALTER TABLE zdata_trail_fitting RENAME TO zdata_trail_fitting_opt2;
ALTER TABLE search_sync_outbox RENAME TO search_sync_outbox_opt2;
ALTER TABLE ods_raw_event_archive RENAME TO ods_raw_event_archive_opt2;

ALTER TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode_ext RENAME TO ods_rt_szdn_snapshot_flow_provcapture_addcode_ext_opt2;
ALTER TABLE ods_lwzxsfsj_fee_records_01_ext RENAME TO ods_lwzxsfsj_fee_records_01_ext_opt2;
ALTER TABLE ods_lwzxsfsj_fee_station_enter_01_ext RENAME TO ods_lwzxsfsj_fee_station_enter_01_ext_opt2;
ALTER TABLE ods_lwzxsfsj_fee_station_exit_01_ext RENAME TO ods_lwzxsfsj_fee_station_exit_01_ext_opt2;

ALTER TABLE ods_rt_szdn_snapshot_flow_addcode_legacy RENAME TO ods_rt_szdn_snapshot_flow_addcode;
ALTER TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy RENAME TO ods_rt_szdn_snapshot_flow_provcapture_addcode;
ALTER TABLE ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy RENAME TO ods_rt_szdn_snapshot_flow_stationcapture_addcode;
ALTER TABLE ods_lwzxsfsj_fee_records_01_legacy RENAME TO ods_lwzxsfsj_fee_records_01;
ALTER TABLE ods_lwzxsfsj_fee_station_enter_01_legacy RENAME TO ods_lwzxsfsj_fee_station_enter_01;
ALTER TABLE ods_lwzxsfsj_fee_station_exit_01_legacy RENAME TO ods_lwzxsfsj_fee_station_exit_01;
ALTER TABLE ods_szdn_province_border_vehicle_weight_newstructure_legacy RENAME TO ods_szdn_province_border_vehicle_weight_newstructure;
ALTER TABLE ods_cxzt_fwqclls_legacy RENAME TO ods_cxzt_fwqclls;
ALTER TABLE zdata_trail_fitting_legacy RENAME TO zdata_trail_fitting;
ALTER TABLE search_sync_outbox_legacy RENAME TO search_sync_outbox;

COMMIT;

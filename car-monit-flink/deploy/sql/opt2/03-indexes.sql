-- ============================================================================
-- opt2（第十四轮）索引定义：时间/车牌索引一律 ASC；outbox 部分索引；weight/cxzt
-- 补时间+车牌访问路径；trail 三棵索引去 INCLUDE/去 tiebreaker。
--
-- 幂等：约束用 DO $$ ... IF NOT EXISTS ... END $$; 包一层，索引一律 IF NOT EXISTS，
--       供模拟器 --bulk-index-mode（删二级索引 → COPY → 按本脚本重建）重复执行。
-- 另含 2026-12-26 千万级实测补充的 4 棵查询索引（见 deploy/repro/62_perf_indexes.sql）：
--       门架时间 btree / 门架+时间 / 路段+时间 / 收费流水门架+时间。
-- ============================================================================
SET search_path TO jl_data01;

-- 门架抓拍

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_flow_gantry') THEN
    ALTER TABLE "ods_rt_szdn_snapshot_flow_addcode" ADD CONSTRAINT pk_opt2_flow_gantry PRIMARY KEY (big_id);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_time ON "ods_rt_szdn_snapshot_flow_addcode" USING brin (snapshottime) WITH (pages_per_range = 32);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_time_btree ON "ods_rt_szdn_snapshot_flow_addcode" (snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_plate_time ON "ods_rt_szdn_snapshot_flow_addcode" (plate, snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_gantry_time ON "ods_rt_szdn_snapshot_flow_addcode" (gantry_id, snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_section_time ON "ods_rt_szdn_snapshot_flow_addcode" (section_id, snapshottime);
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_gantry_datauuid ON "ods_rt_szdn_snapshot_flow_addcode" (datauuid);

-- 省界抓拍

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_flow_prov') THEN
    ALTER TABLE "ods_rt_szdn_snapshot_flow_provcapture_addcode" ADD CONSTRAINT pk_opt2_flow_prov PRIMARY KEY (big_id);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_flow_prov_time ON "ods_rt_szdn_snapshot_flow_provcapture_addcode" (headcapturetime);

-- 收费站抓拍

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_flow_station') THEN
    ALTER TABLE "ods_rt_szdn_snapshot_flow_stationcapture_addcode" ADD CONSTRAINT pk_opt2_flow_station PRIMARY KEY (big_id);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_flow_station_time ON "ods_rt_szdn_snapshot_flow_stationcapture_addcode" (snapshottime);

-- 收费流水

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_flow_fee') THEN
    ALTER TABLE "ods_lwzxsfsj_fee_records_01" ADD CONSTRAINT pk_opt2_flow_fee PRIMARY KEY (big_id);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_time ON "ods_lwzxsfsj_fee_records_01" (transtime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_plate_time ON "ods_lwzxsfsj_fee_records_01" (plate, transtime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_gantry_time ON "ods_lwzxsfsj_fee_records_01" (gantry_id, transtime);
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_fee_cid ON "ods_lwzxsfsj_fee_records_01" (cid) WHERE cid IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_enter_cid ON "ods_lwzxsfsj_fee_station_enter_01" (cid) WHERE cid IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_exit_cid ON "ods_lwzxsfsj_fee_station_exit_01" (cid) WHERE cid IS NOT NULL;

-- 入口站流水

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_flow_enter') THEN
    ALTER TABLE "ods_lwzxsfsj_fee_station_enter_01" ADD CONSTRAINT pk_opt2_flow_enter PRIMARY KEY (big_id);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_flow_enter_time ON "ods_lwzxsfsj_fee_station_enter_01" (entime);

-- 出口站流水

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_flow_exit') THEN
    ALTER TABLE "ods_lwzxsfsj_fee_station_exit_01" ADD CONSTRAINT pk_opt2_flow_exit PRIMARY KEY (big_id);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_flow_exit_time ON "ods_lwzxsfsj_fee_station_exit_01" (extime);

-- 39 号扩展表（1:1，big_id 主键）

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_prov_ext') THEN
    ALTER TABLE "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext" ADD CONSTRAINT pk_opt2_prov_ext PRIMARY KEY (big_id);
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_fee_ext') THEN
    ALTER TABLE "ods_lwzxsfsj_fee_records_01_ext" ADD CONSTRAINT pk_opt2_fee_ext PRIMARY KEY (big_id);
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_enter_ext') THEN
    ALTER TABLE "ods_lwzxsfsj_fee_station_enter_01_ext" ADD CONSTRAINT pk_opt2_enter_ext PRIMARY KEY (big_id);
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_exit_ext') THEN
    ALTER TABLE "ods_lwzxsfsj_fee_station_exit_01_ext" ADD CONSTRAINT pk_opt2_exit_ext PRIMARY KEY (big_id);
  END IF;
END $$;

-- 省界称重

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_flow_weight') THEN
    ALTER TABLE "ods_szdn_province_border_vehicle_weight_newstructure" ADD CONSTRAINT pk_opt2_flow_weight PRIMARY KEY (datauuid);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_flow_weight_plate_time ON "ods_szdn_province_border_vehicle_weight_newstructure" (plate, check_time);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_weight_time ON "ods_szdn_province_border_vehicle_weight_newstructure" (check_time);

-- 服务区流水

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_flow_cxzt') THEN
    ALTER TABLE "ods_cxzt_fwqclls" ADD CONSTRAINT pk_opt2_flow_cxzt PRIMARY KEY (big_id);
  END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_flow_cxzt_datauuid ON "ods_cxzt_fwqclls" (datauuid);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_cxzt_plate_time ON "ods_cxzt_fwqclls" (plate, crosstime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_cxzt_time ON "ods_cxzt_fwqclls" (crosstime);

-- 轨迹聚合表（按 extime 月分区，父表建分区索引并自动下发至全部月分区）

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_trail_fitting') THEN
    ALTER TABLE "zdata_trail_fitting" ADD CONSTRAINT pk_opt2_trail_fitting PRIMARY KEY (big_id, extime);
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'uq_opt2_trail_fitting_cid_extime') THEN
    ALTER TABLE "zdata_trail_fitting" ADD CONSTRAINT uq_opt2_trail_fitting_cid_extime UNIQUE (cid, extime);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_time ON "zdata_trail_fitting" (extime);
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_plate_time ON "zdata_trail_fitting" (plate, extime);
CREATE INDEX IF NOT EXISTS ix_opt2_trail_fitting_cid ON "zdata_trail_fitting" (cid);

-- ES 同步 Outbox

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_sync_outbox') THEN
    ALTER TABLE "search_sync_outbox" ADD CONSTRAINT pk_opt2_sync_outbox PRIMARY KEY (id);
  END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS uq_opt2_sync_outbox_event_id ON "search_sync_outbox" (event_id);
CREATE INDEX IF NOT EXISTS ix_opt2_sync_outbox_pending ON "search_sync_outbox" (id) WHERE status = 0;

-- 原始事件归档

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_opt2_raw_archive') THEN
    ALTER TABLE "ods_raw_event_archive" ADD CONSTRAINT pk_opt2_raw_archive PRIMARY KEY (event_id);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS ix_opt2_raw_archive_time ON "ods_raw_event_archive" (capture_time);
CREATE INDEX IF NOT EXISTS ix_opt2_raw_archive_plate_time ON "ods_raw_event_archive" (plate_raw, capture_time);

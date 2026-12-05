-- ============================================================================
-- 幂等唯一键与查询索引
-- @description
--   写入侧：ODS 表需要稳定唯一键，Sink 使用 ON CONFLICT DO NOTHING 实现「至少一次投递 → 一次入库」。
--   查询侧：按 8 亿级架构设计的访问路径建立索引（时间范围 + 车牌），避免全表扫描。
--   注意：索引在 8 亿级表上创建耗时长，生产应使用 CREATE INDEX CONCURRENTLY 并错峰执行。
-- @author deepseek-v4.1-flash
-- @date 2026-12-02
-- ============================================================================

SET search_path TO jl_data01;

-- ---------------------------------------------------------------------------
-- 一、ODS 幂等唯一键
-- ---------------------------------------------------------------------------
-- 现网 DDL 的主键是独立 ALTER TABLE 语句，裁剪后未随建表语句带入；
-- 这里统一用唯一索引补齐，ON CONFLICT 只要求存在唯一索引，不要求是主键。
CREATE UNIQUE INDEX IF NOT EXISTS uq_gantry_big_id
  ON ods_rt_szdn_snapshot_flow_addcode (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_prov_big_id
  ON ods_rt_szdn_snapshot_flow_provcapture_addcode (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_station_big_id
  ON ods_rt_szdn_snapshot_flow_stationcapture_addcode (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_fee_records_big_id
  ON ods_lwzxsfsj_fee_records_01 (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_fee_station_exit_big_id
  ON ods_lwzxsfsj_fee_station_exit_01 (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_service_area_big_id
  ON ods_cxzt_fwqclls (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_fee_station_enter_big_id
  ON ods_lwzxsfsj_fee_station_enter_01 (big_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_border_weighing_datauuid
  ON ods_szdn_province_border_vehicle_weight_newstructure (datauuid);
CREATE UNIQUE INDEX IF NOT EXISTS uq_service_area_datauuid
  ON ods_cxzt_fwqclls (datauuid);
CREATE UNIQUE INDEX IF NOT EXISTS uq_gantry_code
  ON ods_szdn_gantry (gantry_code);
CREATE UNIQUE INDEX IF NOT EXISTS uq_toll_code
  ON ods_szdn_toll (toll_code);

-- ---------------------------------------------------------------------------
-- 二、流水表查询索引（时间范围 + 车牌模糊）
-- ---------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_gantry_snapshottime
  ON ods_rt_szdn_snapshot_flow_addcode (snapshottime DESC, big_id);
CREATE INDEX IF NOT EXISTS idx_gantry_plate_time
  ON ods_rt_szdn_snapshot_flow_addcode (platenumber, snapshottime DESC);
CREATE INDEX IF NOT EXISTS idx_gantry_org_time
  ON ods_rt_szdn_snapshot_flow_addcode (orgcode, snapshottime DESC);

CREATE INDEX IF NOT EXISTS idx_fee_records_transtime
  ON ods_lwzxsfsj_fee_records_01 (transtime DESC, big_id);
CREATE INDEX IF NOT EXISTS idx_fee_records_plate_time
  ON ods_lwzxsfsj_fee_records_01 (vehicleplate, transtime DESC);

CREATE INDEX IF NOT EXISTS idx_station_snapshottime
  ON ods_rt_szdn_snapshot_flow_stationcapture_addcode (snapshottime DESC, big_id);

CREATE INDEX IF NOT EXISTS idx_prov_headcapturetime
  ON ods_rt_szdn_snapshot_flow_provcapture_addcode (headcapturetime DESC, big_id);

CREATE INDEX IF NOT EXISTS idx_enter_entime
  ON ods_lwzxsfsj_fee_station_enter_01 (entime DESC);
CREATE INDEX IF NOT EXISTS idx_exit_extime
  ON ods_lwzxsfsj_fee_station_exit_01 (extime DESC);

-- ---------------------------------------------------------------------------
-- 三、轨迹表索引（查询接口 /carTrackQueryByCarNo：车牌 + extime 范围）
-- ---------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_trail_fitting_extime
  ON zdata_trail_fitting (extime DESC, cid);
CREATE INDEX IF NOT EXISTS idx_trail_fitting_plate
  ON zdata_trail_fitting (envehicleid, extime DESC);
CREATE INDEX IF NOT EXISTS idx_trail_fitting_cid
  ON zdata_trail_fitting (cid);

-- ---------------------------------------------------------------------------
-- 四、归档与 Outbox 索引
-- ---------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_raw_archive_capture_time
  ON ods_raw_event_archive (capture_time DESC);
CREATE INDEX IF NOT EXISTS idx_raw_archive_plate
  ON ods_raw_event_archive (plate_key, capture_time DESC);
CREATE INDEX IF NOT EXISTS idx_outbox_status
  ON search_sync_outbox (status, id);

-- Outbox 幂等键：同一轨迹版本重复发布（checkpoint 重放）不得产生多条 ES 同步事件。
-- 现网若已存在重复 event_id，需先按 event_id 去重再建唯一索引，否则会失败。
CREATE UNIQUE INDEX IF NOT EXISTS uq_outbox_event_id
  ON search_sync_outbox (event_id);

-- ---------------------------------------------------------------------------
-- 五、主键与 REPLICA IDENTITY（逻辑复制 / CDC 的前提，别删）
-- ---------------------------------------------------------------------------
-- 只建唯一索引不够：pg_class.relreplident 仍是 'i'，但没有任何索引被标记为
-- replica identity，PG 判定该表「没有 replica identity」。一旦表进了 publication
-- 且 publish 含 delete/update（默认含），源库会直接拒绝写入：
--   ERROR: cannot delete from table "..." because it does not have a replica identity
--          and publishes deletes
-- 后果不是 CDC 报错，而是**业务侧的 DELETE/UPDATE 全部失败**，且 CDC 永远收不到
-- 更新/删除事件，ES 只能新增不能改删。
--
-- ADD CONSTRAINT ... PRIMARY KEY USING INDEX 复用上面的唯一索引：不重建、不额外耗时，
-- 只是把索引「认领」为主键。随后 REPLICA IDENTITY DEFAULT 让 PG 用主键做身份标识。
DO $$
DECLARE
  pair text[];
BEGIN
  FOREACH pair SLICE 1 IN ARRAY ARRAY[
    ['ods_rt_szdn_snapshot_flow_addcode', 'pk_gantry_big_id', 'uq_gantry_big_id'],
    ['ods_rt_szdn_snapshot_flow_provcapture_addcode', 'pk_prov_big_id', 'uq_prov_big_id'],
    ['ods_rt_szdn_snapshot_flow_stationcapture_addcode', 'pk_station_big_id', 'uq_station_big_id'],
    ['ods_lwzxsfsj_fee_records_01', 'pk_fee_records_big_id', 'uq_fee_records_big_id'],
    ['ods_lwzxsfsj_fee_station_enter_01', 'pk_fee_station_enter_big_id', 'uq_fee_station_enter_big_id'],
    ['ods_lwzxsfsj_fee_station_exit_01', 'pk_fee_station_exit_big_id', 'uq_fee_station_exit_big_id'],
    ['ods_cxzt_fwqclls', 'pk_service_area_big_id', 'uq_service_area_big_id']
  ]
  LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = pair[2]) THEN
      EXECUTE format('ALTER TABLE %I ADD CONSTRAINT %I PRIMARY KEY USING INDEX %I',
                     pair[1], pair[2], pair[3]);
    END IF;
    EXECUTE format('ALTER TABLE %I REPLICA IDENTITY DEFAULT', pair[1]);
  END LOOP;
END $$;

-- 过磅表的主键是 datauuid（唯一索引建在 datauuid 上，非 big_id）
ALTER TABLE ods_szdn_province_border_vehicle_weight_newstructure
  ALTER COLUMN datauuid SET NOT NULL;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pk_border_datauuid') THEN
    ALTER TABLE ods_szdn_province_border_vehicle_weight_newstructure
      ADD CONSTRAINT pk_border_datauuid PRIMARY KEY USING INDEX uq_border_weighing_datauuid;
  END IF;
END $$;
ALTER TABLE ods_szdn_province_border_vehicle_weight_newstructure REPLICA IDENTITY DEFAULT;

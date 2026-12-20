-- 表结构缺陷实机复现（PostgreSQL 16.16；分区/唯一约束语义与 18 一致）
-- 目的：用仓库自带的 opt2 DDL 与 Flink Sink 的真实 SQL，证明"执行即失败"。

DROP SCHEMA IF EXISTS repro CASCADE;
CREATE SCHEMA repro;
SET search_path TO repro;

-- ============ R1：opt2 轨迹表（18 列）建表成功 ============
CREATE TABLE "zdata_trail_fitting_opt2" (
  "extime" timestamp(6),
  "entime" timestamp(6),
  "en_station_id" smallint,
  "ex_station_id" smallint,
  "en_lane_id" smallint,
  "ex_lane_id" smallint,
  "en_axle_count" smallint,
  "en_vehicle_class" smallint,
  "ex_vehicle_class" smallint,
  "en_vehicle_type" smallint,
  "ex_vehicle_type" smallint,
  "en_weight" integer,
  "ex_weight" integer,
  "trail_type" smallint,
  "point_count" smallint,
  "plate" varchar(16),
  "trailpoints_bin" bytea,
  "cid" bytea
);
\echo 'R1 opt2 trail table created OK'

-- ============ R2：Flink Sink 现有 INSERT（19 列老名）→ 必须报列不存在 ============
\echo '--- R2: Flink sink INSERT against opt2 table (expect ERROR) ---'
INSERT INTO repro.zdata_trail_fitting_opt2
  (cid, enaxlecount, entime, entolllaneid, entollstationid, entollstationname,
   envehicleclass, envehicleid, envehicletype, enweight,
   extime, extolllaneid, extollstationid, extollstationname, exvehicleclass,
   exvehicleid, exvehicletype, exweight, trailpoints, trailtype)
VALUES
  ('x', 1, now(), 'l', 's', 'n', 1, 'p', 1, 1, now(), 'l', 's', 'n', 1, 'p', 1, 1, ARRAY['p'], 1);

-- ============ R3：opt2 门架表（26 列）+ MyBatis 现有 WHERE（老列名） ============
CREATE TABLE "ods_gantry_opt2" (
  "big_id" bigint,
  "snapshottime" timestamp(6),
  "receivedtime" timestamp(6),
  "loadtime" timestamp(6),
  "lon" integer,
  "lat" integer,
  "device_ip" integer,
  "siteid" smallint,
  "gantry_id" smallint,
  "road_id" smallint,
  "section_id" smallint,
  "toll_id" smallint,
  "org_id" smallint,
  "laneid" smallint,
  "plate_color" smallint,
  "plate_type" smallint,
  "plate_confidence" smallint,
  "car_brand" smallint,
  "car_color" smallint,
  "car_type" smallint,
  "direction" smallint,
  "gradelevel" smallint,
  "datasource" smallint,
  "cameratype" smallint,
  "plate" varchar(16),
  "datauuid" uuid
);
\echo 'R3 opt2 gantry table created OK'

\echo '--- R3b: existing MyBatis SELECT/WHERE against opt2 table (expect ERROR) ---'
SELECT t.big_id, t.gantryname, t.roadname, t.tollname, t.orgname
FROM repro.ods_gantry_opt2 t
WHERE t.gantryname LIKE '%' || 'x' || '%'
  AND t.snapshottime >= to_timestamp('2026-12-19 00:00:00','yyyy-mm-dd HH24:MI:SS');

-- ============ R4：opt2 主键 + 按时间分区 → 必须报"唯一约束必须含分区键" ============
\echo '--- R4: PK(big_id) on table partitioned by snapshottime (expect ERROR) ---'
CREATE TABLE "ods_gantry_part" (LIKE repro.ods_gantry_opt2)
  PARTITION BY RANGE ("snapshottime");
ALTER TABLE repro.ods_gantry_part ADD CONSTRAINT pk_gantry_part PRIMARY KEY ("big_id");

-- ============ R5：06-cold-hot 的做法（只在子分区加 PK） → 建得上，但父表 ON CONFLICT 失败 ============
\echo '--- R5: PK on child partition only, then ON CONFLICT on parent (expect ERROR) ---'
CREATE TABLE "t_hot" (LIKE repro.ods_gantry_opt2) PARTITION BY RANGE ("snapshottime");
CREATE TABLE "t_hot_p1" PARTITION OF repro.t_hot
  FOR VALUES FROM ('2026-12-01') TO ('2027-01-01');
CREATE TABLE "t_hot_pmax" PARTITION OF repro.t_hot
  FOR VALUES FROM ('2027-01-01') TO (MAXVALUE);
ALTER TABLE repro.t_hot_p1 ADD CONSTRAINT pk_t_hot_p1 PRIMARY KEY ("big_id");
ALTER TABLE repro.t_hot_pmax ADD CONSTRAINT pk_t_hot_pmax PRIMARY KEY ("big_id");
\echo 'R5a: child-level PK accepted (local uniqueness only)'
INSERT INTO repro.t_hot (big_id, snapshottime, plate)
VALUES (1, '2026-12-19 10:00:00', '赣A1')
ON CONFLICT ("big_id") DO NOTHING;

-- ============ R6：生产 UNIQUE(cid, extime) 与 opt2"去唯一"对比 ============
\echo '--- R6: opt2 loses UNIQUE(cid, extime) (expect duplicate rows allowed) ---'
CREATE TABLE repro.t_uniq_opt2 (cid bytea, extime timestamp(6));
CREATE INDEX ix_cid ON repro.t_uniq_opt2 (cid);
INSERT INTO repro.t_uniq_opt2 VALUES ('\x01', '2026-12-19 10:00:00'), ('\x01', '2026-12-19 10:00:00');
SELECT count(*) AS rows_after_dup_insert FROM repro.t_uniq_opt2;

-- ============================================================================
-- openGauss 7.0 轨迹表建表脚本
--
-- 与 PostgreSQL 版的差异（为什么不能直接复用 02-trail-tables.sql）：
--   1) openGauss 不支持 `CREATE TABLE ... PARTITION BY RANGE (...)` + `PARTITION OF`，
--      它用 Oracle 风格 `PARTITION BY RANGE (col) (PARTITION p VALUES LESS THAN (...))`；
--   2) openGauss 没有 `pg_partitioned_table`，原 `ensure_trail_partition()` 函数依赖该目录，
--      建不出来，所以这里**不建分区**，改成单张列存表；
--   3) citus columnar 不支持 UPDATE/DELETE，上一版才要拆冷热分区；openGauss 列存**支持**
--      UPDATE/DELETE，Flink Sink 的「按 cid + 日窗口 DELETE 后 INSERT」可以原样工作，
--      因此不需要 _p_hist / _p_hot / _p_max 三件套。
--
-- 代价：失去按 extime 的分区裁剪，大范围查询要扫全表。10M 行量级可接受，
--      2 亿行以上建议改成 openGauss 的 Oracle 风格月分区（见 docs/flink/20 §6 待办）。
-- ============================================================================

SET search_path TO jl_data01;

DROP TABLE IF EXISTS jl_data01.zdata_trail_fitting CASCADE;

CREATE TABLE jl_data01.zdata_trail_fitting (
  "cid" text,
  "enaxlecount" int2,
  "entime" timestamp(6),
  "entolllaneid" text,
  "entollstationid" text,
  "entollstationname" text,
  "envehicleclass" int2,
  "envehicleid" text,
  "envehicletype" int2,
  "enweight" int4,
  "extime" timestamp(6),
  "extolllaneid" text,
  "extollstationid" text,
  "extollstationname" text,
  "exvehicleclass" int2,
  "exvehicleid" text,
  "exvehicletype" int2,
  "exweight" int4,
  "trailpoints" text[] NOT NULL,
  "trailtype" int4
)
WITH (ORIENTATION=COLUMN, COMPRESSION=LOW);

COMMENT ON TABLE jl_data01.zdata_trail_fitting IS '车辆出入口拟合轨迹表（openGauss 列存，非分区）';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting.cid IS '轨迹唯一标识（cid）';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting.trailpoints IS '拟合轨迹点集合，每个元素一条 JSON 字符串';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting.trailtype IS '轨迹类型：0=不完整，1=完整';

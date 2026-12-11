-- 湖仓表（Iceberg v2 / Spark SQL）
-- 由 tools/unified-platform/gen_migrations.py 从 appendix/E-核心DDL.sql 生成，请勿手改。
-- 执行：spark-sql --master yarn -f <file>（Flyway 不支持 USING iceberg）

CREATE TABLE IF NOT EXISTS lake.gold.dws_gantry_traffic_5m (
  bucket_start    timestamp,
  gantry_id       string,
  travel_direction string,
  capture_count   bigint,
  vehicle_count   bigint,
  passenger_count bigint,
  truck_count     bigint,
  approximate     boolean,
  metric_version  string,
  computed_at     timestamp
)
USING iceberg
PARTITIONED BY (days(bucket_start))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='134217728');

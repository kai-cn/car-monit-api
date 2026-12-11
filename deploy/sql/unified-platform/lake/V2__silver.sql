-- 湖仓表（Iceberg v2 / Spark SQL）
-- 由 tools/unified-platform/gen_migrations.py 从 appendix/E-核心DDL.sql 生成，请勿手改。
-- 执行：spark-sql --master yarn -f <file>（Flyway 不支持 USING iceberg）

CREATE TABLE IF NOT EXISTS lake.silver.dwd_vehicle_trajectory (
  trajectory_id      string        COMMENT 'sha256(plateToken|entry|exit|...)',
  trajectory_version int           COMMENT '同 ID 修订递增',
  cid                string        COMMENT '在线兼容键',
  cid_algorithm      string        COMMENT 'md5-v1',
  plate_token        string,
  entry_station      string,
  entry_time         timestamp,
  exit_station       string,
  exit_time          timestamp,
  point_count        int,
  completion_status  string        COMMENT 'OPEN/ENTRY_ONLY/EXIT_ONLY/COMPLETE/UNKNOWN',
  route_scope        string        COMMENT 'WITHIN_PROVINCE/CROSS_PROVINCE/UNKNOWN',
  policy_version     string,
  algorithm_version  string,
  quality_flags      array<string>,
  generated_at       timestamp,
  is_deleted         boolean       DEFAULT false
)
USING iceberg
PARTITIONED BY (days(entry_time))
TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');

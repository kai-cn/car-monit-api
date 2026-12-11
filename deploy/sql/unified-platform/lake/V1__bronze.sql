-- 湖仓表（Iceberg v2 / Spark SQL）
-- 由 tools/unified-platform/gen_migrations.py 从 appendix/E-核心DDL.sql 生成，请勿手改。
-- 执行：spark-sql --master yarn -f <file>（Flyway 不支持 USING iceberg）

CREATE TABLE IF NOT EXISTS lake.bronze.bronze_raw_event (
  ingest_id           string        COMMENT 'ULID，物理主键，Archive 生成',
  event_id            string        COMMENT '来源幂等键',
  source_key          string        COMMENT '来源主键',
  source_version      string        COMMENT '来源版本/LSN/Outbox ID，可空',
  version_quality     string        COMMENT 'ORDERED | SOURCE_VERSION_UNKNOWN',
  operation           string        COMMENT 'INSERT/UPDATE/DELETE/SNAPSHOT/REPAIR',
  dedupe_key          string        COMMENT 'event_id|source_version|operation 等三种规则',
  payload_hash        string        COMMENT 'JCS 五字段 SHA-256',
  is_duplicate        boolean       COMMENT '逻辑重复标记',
  duplicate_of        string        COMMENT '首个 ingest_id',
  source_system       string,
  source_event_type   string,
  event_time          timestamp     COMMENT '业务时间（UTC）',
  ingest_time         timestamp     COMMENT '平台接收时间（UTC）',
  business_date       date          COMMENT 'Asia/Shanghai 业务日',
  kafka_topic         string,
  kafka_partition     int,
  kafka_offset        bigint,
  raw_ref             string        COMMENT 'bronze://topic/partition/offset',
  schema_version      int,
  payload_cipher      binary        COMMENT '加密原始 payload（或明文 JSON 的压缩列，按密级）',
  plate_token         string        COMMENT 'HMAC token，仅湖仓',
  plate_raw_cipher    binary        COMMENT '明文车牌密文，受限，可空',
  tombstone           boolean       COMMENT 'DELETE 墓碑',
  archive_source      string        COMMENT 'KAFKA | REPAIR',
  ingested_at         timestamp     COMMENT '写入时间（UTC）'
)
USING iceberg
PARTITIONED BY (days(event_time))
TBLPROPERTIES (
  'format-version' = '2',
  'write.target-file-size-bytes' = '268435456',
  'write.parquet.compression-codec' = 'zstd',
  'write.distribution-mode' = 'hash',
  'write.metadata.delete-after-commit.enabled' = 'true',
  'write.metadata.previous-versions-max' = '20'
);

-- 说明：
--   * 每次投递写一行；is_duplicate/duplicate_of 表达逻辑重复，不做物理去重。
--   * dedupe_key 规则：
--       有 source_version：event_id|source_version|operation
--       无版本有 offset ：event_id|offset:{topic}:{partition}:{offset}
--       都无           ：event_id|operation|payload_hash + SOURCE_VERSION_UNKNOWN
--   * payload_hash = SHA-256(JCS({source_system,source_event_type,source_key,operation,payload}))
--   * 分区仅按天；不按 plate_token（高基数）。

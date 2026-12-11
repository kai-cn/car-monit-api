-- =====================================================================
-- 附录 E：核心 DDL（v1.0，2026-12-11）
-- 说明：
--   1) 本文件是设计基线 DDL，不是生产变更脚本；执行前需按目标引擎方言复核。
--   2) `lake.*` 为 Iceberg 表（Spark/Flink SQL），`ctl.*` 为控制面 PostgreSQL/GaussDB 表。
--   3) 所有时间列为 timestamptz（UTC）；业务日期由 event_time 派生。
--   4) 禁止在 Iceberg 表中存图片/视频二进制；只存 image_id/object_key/sha256。
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Bronze 原始事件（append-only，唯一历史权威，自 bronze_start_at 起）
-- ---------------------------------------------------------------------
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

-- ---------------------------------------------------------------------
-- 2. 摄取审计（只记重复/冲突/墓碑，不参与 Silver 合并）
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ctl.ingest_audit (
  audit_id        varchar(26) PRIMARY KEY,      -- ULID
  ingest_id       varchar(26) NOT NULL,         -- 本次重复行
  duplicate_of    varchar(26) NOT NULL,         -- 首个 ingest_id
  dedupe_key      varchar(512) NOT NULL,
  payload_hash    varchar(64) NOT NULL,
  event_id        varchar(128) NOT NULL,
  source_system   varchar(64) NOT NULL,
  reason          varchar(32) NOT NULL,         -- EXACT_DUPLICATE / PAYLOAD_CONFLICT / DELETE_TOMBSTONE
  detected_at     timestamptz NOT NULL DEFAULT now(),
  detail          jsonb
);
CREATE INDEX IF NOT EXISTS idx_ingest_audit_dedupe ON ctl.ingest_audit(dedupe_key, detected_at);
CREATE INDEX IF NOT EXISTS idx_ingest_audit_event  ON ctl.ingest_audit(event_id);

-- 行数规则（MVE-1）：
--   相同 INSERT ×3        -> Bronze 3 / is_duplicate 2 / audit 2
--   INSERT(v1)+UPDATE(v2) -> Bronze 2 / is_duplicate 0 / audit 0
--   空版本不同 payload ×2 -> Bronze 2 / is_duplicate 0 / audit 0
--   同版本不同 payload    -> Bronze 2 / is_duplicate 0 / audit 1 (PAYLOAD_CONFLICT)
--   DELETE 重放           -> Bronze 1 tombstone / is_duplicate 0 / audit 1

-- ---------------------------------------------------------------------
-- 3. Bronze 起点（按 topic/partition 记录权威起点）
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ctl.bronze_start_at (
  topic              varchar(128) NOT NULL,
  partition_id       int          NOT NULL,
  start_offset       bigint       NOT NULL,
  start_ingest_time  timestamptz  NOT NULL,
  consumer_group     varchar(128) NOT NULL,
  created_at         timestamptz  NOT NULL DEFAULT now(),
  PRIMARY KEY (topic, partition_id)
);

-- ---------------------------------------------------------------------
-- 4. 历史缺口（按 topic/partition 的 offset 区间，业务签字）
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ctl.pre_bronze_gap (
  gap_id             varchar(32) PRIMARY KEY,
  topic              varchar(128) NOT NULL,
  partition_id       int          NOT NULL,
  gap_from_offset    bigint       NOT NULL,
  gap_to_offset      bigint       NOT NULL,
  reason             varchar(64)  NOT NULL,   -- RETENTION_EXPIRED / CONSUMER_DOWN / NO_CAPACITY / OTHER
  estimated_rows     bigint,
  business_owner     varchar(64),
  signed_status      varchar(16)  NOT NULL DEFAULT 'PENDING', -- PENDING/SIGNED/REJECTED
  signed_at          timestamptz,
  evidence_ref       varchar(512),
  created_at         timestamptz  NOT NULL DEFAULT now(),
  CONSTRAINT ck_gap_range CHECK (gap_to_offset >= gap_from_offset)
);
CREATE INDEX IF NOT EXISTS idx_gap_topic ON ctl.pre_bronze_gap(topic, partition_id, gap_from_offset);

-- ---------------------------------------------------------------------
-- 5. 修订流落库（在线/湖仓共用；在线默认只读展示）
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ctl.trail_revision (
  revision_id     varchar(32) PRIMARY KEY,
  event_id        varchar(128) NOT NULL,
  cid             varchar(64),
  trajectory_id   varchar(128),
  operation       varchar(16) NOT NULL,        -- UPDATE / DELETE
  source_version  varchar(128),
  before_hash     varchar(64),
  after_hash      varchar(64),
  patch           jsonb,
  operator_id     varchar(64) NOT NULL,
  reason          varchar(256),
  occurred_at     timestamptz NOT NULL,
  applied_online  boolean NOT NULL DEFAULT false,
  created_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_revision_event ON ctl.trail_revision(event_id, occurred_at);
CREATE INDEX IF NOT EXISTS idx_revision_cid   ON ctl.trail_revision(cid, occurred_at);

-- ---------------------------------------------------------------------
-- 6. 调度选主（唯一版本：DB advisory lock + epoch fencing）
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ctl.leader_epoch (
  lock_name   varchar(64) PRIMARY KEY,          -- car-monit:scheduler / metrics-materializer / dws-worker
  epoch       bigint      NOT NULL DEFAULT 0,
  owner_id    varchar(128) NOT NULL,
  lease_until timestamptz NOT NULL,
  updated_at  timestamptz NOT NULL DEFAULT now()
);

-- 获取：
--   SELECT pg_try_advisory_lock(hashtext('car-monit:scheduler'));
--   UPDATE ctl.leader_epoch
--      SET epoch = epoch + 1, owner_id = :pod, lease_until = now() + interval '30 seconds', updated_at = now()
--    WHERE lock_name = 'car-monit:scheduler'
--    RETURNING epoch;
-- 续租：每 10s 更新 lease_until；写操作必须校验：
--   epoch >= (SELECT epoch FROM ctl.leader_epoch WHERE lock_name=:name)
--   AND lease_until > now()

-- ---------------------------------------------------------------------
-- 7. 导出任务（审批、对象存储、审计）
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ctl.export_task (
  task_id         varchar(32) PRIMARY KEY,
  user_id         varchar(64) NOT NULL,
  tenant_id       varchar(64) NOT NULL,
  org_scope       text        NOT NULL,
  mode            varchar(16) NOT NULL,         -- DISPLAY / FULL
  export_type     varchar(32) NOT NULL,         -- SYNC / ASYNC
  time_from       timestamptz NOT NULL,
  time_to         timestamptz NOT NULL,
  fields_hash     varchar(64) NOT NULL,
  status          varchar(16) NOT NULL,         -- PENDING/RUNNING/SUCCEEDED/FAILED/EXPIRED/CANCELED
  object_key      varchar(512),
  expires_at      timestamptz,
  approval_id     varchar(64),
  approval_jti    varchar(64),
  row_count       bigint,
  purpose         varchar(256),
  requested_by    varchar(64) NOT NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  error           text
);
CREATE INDEX IF NOT EXISTS idx_export_user   ON ctl.export_task(user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_export_status ON ctl.export_task(status, created_at);

-- ---------------------------------------------------------------------
-- 8. 图片元数据（在线 90 天；全量同步到 Iceberg dwd_vehicle_image）
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ctl.image_catalog (
  image_id        varchar(32) PRIMARY KEY,      -- img_ + base32(sha256)[0:26]
  event_id        varchar(128) NOT NULL,
  bucket          varchar(64) NOT NULL,
  object_key      varchar(512) NOT NULL,
  content_type    varchar(32) NOT NULL DEFAULT 'image/jpeg',
  size_bytes      bigint NOT NULL,
  sha256          char(64) NOT NULL,
  width           int,
  height          int,
  capture_time    timestamptz NOT NULL,
  facility_type   varchar(32) NOT NULL,
  facility_id     varchar(64) NOT NULL,
  plate_token     varchar(128),
  storage_class   varchar(16) NOT NULL DEFAULT 'STANDARD',
  retention_class varchar(16) NOT NULL DEFAULT 'R30',
  legal_hold      boolean NOT NULL DEFAULT false,
  ref_count       int NOT NULL DEFAULT 1,
  status          varchar(16) NOT NULL DEFAULT 'OK', -- OK/PENDING_OBJECT/MISSING/CORRUPT/DELETED
  created_at      timestamptz NOT NULL DEFAULT now(),
  deleted_at      timestamptz,
  CONSTRAINT ck_ref_count CHECK (ref_count >= 0)
);
CREATE INDEX IF NOT EXISTS idx_image_event    ON ctl.image_catalog(event_id);
CREATE INDEX IF NOT EXISTS idx_image_facility ON ctl.image_catalog(facility_id, capture_time DESC);
CREATE INDEX IF NOT EXISTS idx_image_sha      ON ctl.image_catalog(sha256);
CREATE INDEX IF NOT EXISTS idx_image_retention ON ctl.image_catalog(retention_class, capture_time);

CREATE TABLE IF NOT EXISTS ctl.image_deletion_audit (
  audit_id      varchar(32) PRIMARY KEY,
  image_id      varchar(32) NOT NULL,
  object_key    varchar(512) NOT NULL,
  sha256        char(64) NOT NULL,
  reason        varchar(64) NOT NULL,          -- RETENTION_EXPIRED / LEGAL_RELEASE / MANUAL
  operator_id   varchar(64) NOT NULL,
  approved_by   varchar(64),
  deleted_at    timestamptz NOT NULL DEFAULT now(),
  detail        jsonb
);

-- ---------------------------------------------------------------------
-- 9. Silver 轨迹发布版本（Iceberg）
-- ---------------------------------------------------------------------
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

-- ---------------------------------------------------------------------
-- 10. Gold 示例（指标表）
-- ---------------------------------------------------------------------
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

-- =====================================================================
-- 附：常用对账 SQL（只读）
-- =====================================================================
-- A. Kafka offset 覆盖（示意，需 offset 表/元数据）
-- SELECT topic, partition_id, min(kafka_offset), max(kafka_offset), count(*)
-- FROM lake.bronze.bronze_raw_event
-- WHERE days(event_time) = date '2026-12-10'
-- GROUP BY topic, partition_id;

-- B. 重复率
-- SELECT count(*) AS total,
--        sum(CASE WHEN is_duplicate THEN 1 ELSE 0 END) AS dup,
--        sum(CASE WHEN is_duplicate THEN 1 ELSE 0 END) * 1.0 / count(*) AS dup_rate
-- FROM lake.bronze.bronze_raw_event
-- WHERE days(event_time) = date '2026-12-10';

-- C. Silver 未收敛版本
-- SELECT event_id, count(*) c
-- FROM lake.silver.dwd_gantry_capture_event
-- WHERE days(event_time) = date '2026-12-10'
-- GROUP BY event_id HAVING count(*) > 1;

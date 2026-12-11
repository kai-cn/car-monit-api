-- 控制面表（PostgreSQL / openGauss）
-- 由 tools/unified-platform/gen_migrations.py 从 appendix/E-核心DDL.sql 生成，请勿手改。
-- 执行：Flyway（baselineOnMigrate=true）或 psql -v ON_ERROR_STOP=1 -f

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

CREATE TABLE IF NOT EXISTS ctl.bronze_start_at (
  topic              varchar(128) NOT NULL,
  partition_id       int          NOT NULL,
  start_offset       bigint       NOT NULL,
  start_ingest_time  timestamptz  NOT NULL,
  consumer_group     varchar(128) NOT NULL,
  created_at         timestamptz  NOT NULL DEFAULT now(),
  PRIMARY KEY (topic, partition_id)
);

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

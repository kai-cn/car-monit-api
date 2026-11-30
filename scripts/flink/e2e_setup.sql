-- =====================================================================
-- Flink 轨迹作业本地端到端验证：数据库初始化（PostgreSQL 16，兼容 GaussDB 语法子集）
-- 用法：
--   PGPASSWORD=car_monit psql -h 127.0.0.1 -U car_monit -d car_monit_test \
--     -v ON_ERROR_STOP=1 -f scripts/flink/e2e_setup.sql
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS jl_data01;

-- latest 表：与现网 zdata_trail_fitting 列一致（本地用普通表代替日分区表）
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting (
    cid               text,
    enaxlecount       int2,
    entime            timestamp(6),
    entolllaneid      text,
    entollstationid   text,
    entollstationname text,
    envehicleclass    int2,
    envehicleid       text,
    envehicletype     int2,
    enweight          int4,
    extime            timestamp(6),
    extolllaneid      text,
    extollstationid   text,
    extollstationname text,
    exvehicleclass    int2,
    exvehicleid       text,
    exvehicletype     int2,
    exweight          int4,
    trailpoints       text[] NOT NULL,
    trailtype         int4
);

-- 不可变版本表（与 resources/sql/v3/008_flink_trail_version.sql 一致）
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_version (
    trajectory_id           varchar(64)  NOT NULL,
    version_uuid            varchar(64)  NOT NULL,
    version_no              bigint       NOT NULL,
    supersedes_version_uuid varchar(64),
    plate_key               varchar(255) NOT NULL,
    trail_type              smallint     NOT NULL,
    point_count             integer      NOT NULL,
    enter_time              timestamp(6),
    exit_time               timestamp(6),
    trail_points            text[]       NOT NULL,
    version_reason          varchar(32)  NOT NULL,
    source_watermark        timestamp(6),
    job_version             varchar(64),
    dictionary_version      bigint,
    created_at              timestamp(6) NOT NULL DEFAULT now(),
    CONSTRAINT pk_zdata_trail_fitting_version PRIMARY KEY (trajectory_id, version_no)
);

CREATE UNIQUE INDEX IF NOT EXISTS uk_zdata_trail_fitting_version_uuid
    ON jl_data01.zdata_trail_fitting_version (version_uuid);

-- 落库 DLQ（单条毒丸隔离）
CREATE TABLE IF NOT EXISTS jl_data01.flink_trail_sink_dlq (
    id            bigserial     PRIMARY KEY,
    version_uuid  varchar(64),
    trajectory_id varchar(64),
    version_no    bigint,
    payload       text,
    error_message varchar(2000),
    created_at    timestamp(6) NOT NULL DEFAULT now()
);

-- ES 同步 Outbox（与 resources/sql/v3/004_sync_tables.sql 的关键列一致）
CREATE TABLE IF NOT EXISTS jl_data01.search_sync_outbox (
    id             bigserial     PRIMARY KEY,
    event_id       varchar(64)   NOT NULL,
    table_name     varchar(64)   NOT NULL,
    pk             varchar(100)  NOT NULL,
    op             varchar(8)    NOT NULL,
    event_time     timestamp(6)  NOT NULL,
    payload        text,
    schema_version int           NOT NULL DEFAULT 1,
    status         varchar(16)   NOT NULL DEFAULT 'PENDING',
    retry_count    int           NOT NULL DEFAULT 0,
    last_error     varchar(500),
    created_at     timestamp(6)  NOT NULL DEFAULT now(),
    sent_at        timestamp(6),
    CONSTRAINT uk_search_sync_outbox_event_id UNIQUE (event_id)
);

TRUNCATE jl_data01.zdata_trail_fitting;
TRUNCATE jl_data01.zdata_trail_fitting_version;
TRUNCATE jl_data01.search_sync_outbox RESTART IDENTITY;

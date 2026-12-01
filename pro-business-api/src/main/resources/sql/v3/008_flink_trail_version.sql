-- 车辆轨迹：版本表 / latest 表 / 检索同步 outbox / 死信表
CREATE SCHEMA IF NOT EXISTS jl_data01;

CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting (
    cid                 text,
    enaxlecount         int2,
    entime              timestamp(6),
    entolllaneid        text,
    entollstationid     text,
    entollstationname   text,
    envehicleclass      int2,
    envehicleid         text,
    envehicletype       int2,
    enweight            int4,
    extime              timestamp(6),
    extolllaneid        text,
    extollstationid     text,
    extollstationname   text,
    exvehicleclass      int2,
    exvehicleid         text,
    exvehicletype       int2,
    exweight            int4,
    trailpoints         text[] NOT NULL,
    trailtype           int4
);

CREATE UNIQUE INDEX IF NOT EXISTS uk_zdata_trail_fitting_cid
    ON jl_data01.zdata_trail_fitting (cid);

CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_version (
    trajectory_id           varchar(64) NOT NULL,
    version_uuid            varchar(64) NOT NULL,
    version_no              bigint NOT NULL,
    supersedes_version_uuid varchar(64),
    plate_key               varchar(255) NOT NULL,
    trail_type              smallint NOT NULL,
    point_count             integer NOT NULL,
    enter_time              timestamp(6),
    exit_time               timestamp(6),
    trail_points            text[] NOT NULL,
    version_reason          varchar(32) NOT NULL,
    source_watermark        timestamp(6),
    job_version             varchar(64),
    dictionary_version      bigint,
    created_at              timestamp(6) NOT NULL DEFAULT now(),
    CONSTRAINT pk_zdata_trail_fitting_version PRIMARY KEY (trajectory_id, version_no)
);

CREATE INDEX IF NOT EXISTS idx_zdata_trail_fitting_version_plate
    ON jl_data01.zdata_trail_fitting_version (plate_key, created_at);

CREATE TABLE IF NOT EXISTS jl_data01.search_sync_outbox (
    id              bigserial PRIMARY KEY,
    event_id        varchar(64) NOT NULL,
    table_name      varchar(64) NOT NULL,
    pk              varchar(100) NOT NULL,
    op              varchar(8) NOT NULL,
    event_time      timestamp(6) NOT NULL,
    payload         text,
    schema_version  int NOT NULL DEFAULT 1,
    status          varchar(16) NOT NULL DEFAULT 'PENDING',
    retry_count     int NOT NULL DEFAULT 0,
    last_error      varchar(500),
    created_at      timestamp(6) NOT NULL DEFAULT now(),
    sent_at         timestamp(6),
    CONSTRAINT uk_search_sync_outbox_event_id UNIQUE (event_id)
);

CREATE INDEX IF NOT EXISTS idx_search_sync_outbox_status
    ON jl_data01.search_sync_outbox (status, created_at);

CREATE TABLE IF NOT EXISTS jl_data01.flink_trail_sink_dlq (
    id              bigserial PRIMARY KEY,
    version_uuid    varchar(64),
    trajectory_id   varchar(64),
    version_no      bigint,
    payload         text,
    error_message   varchar(2000),
    created_at      timestamp(6) NOT NULL DEFAULT now()
);

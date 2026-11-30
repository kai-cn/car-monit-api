-- Flink 轨迹版本表 + 落库 DLQ（GaussDB/openGauss 兼容）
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

CREATE TABLE IF NOT EXISTS jl_data01.flink_trail_sink_dlq (
    id            bigserial     PRIMARY KEY,
    version_uuid  varchar(64),
    trajectory_id varchar(64),
    version_no    bigint,
    payload       text,
    error_message varchar(2000),
    created_at    timestamp(6) NOT NULL DEFAULT now()
);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                   WHERE n.nspname = 'jl_data01' AND c.relname = 'uk_zdata_trail_fitting_version_uuid'
                     AND c.relkind IN ('i','I')) THEN
        EXECUTE 'CREATE UNIQUE INDEX uk_zdata_trail_fitting_version_uuid
                 ON jl_data01.zdata_trail_fitting_version (version_uuid)';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                   WHERE n.nspname = 'jl_data01' AND c.relname = 'idx_zdata_trail_fitting_version_extime'
                     AND c.relkind IN ('i','I')) THEN
        EXECUTE 'CREATE INDEX idx_zdata_trail_fitting_version_extime
                 ON jl_data01.zdata_trail_fitting_version (exit_time)';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                   WHERE n.nspname = 'jl_data01' AND c.relname = 'idx_zdata_trail_fitting_version_plate'
                     AND c.relkind IN ('i','I')) THEN
        EXECUTE 'CREATE INDEX idx_zdata_trail_fitting_version_plate
                 ON jl_data01.zdata_trail_fitting_version (plate_key)';
    END IF;
END $$;

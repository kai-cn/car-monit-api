-- Proposed immutable trajectory version table for openGauss 6.x.
-- Verify partition/constraint syntax and text[] JDBC binding against the production minor release.
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_version (
  trajectory_id varchar(64) NOT NULL,
  version_uuid varchar(64) NOT NULL,
  version_no bigint NOT NULL,
  supersedes_version_uuid varchar(64),
  cid varchar(100) NOT NULL,
  enaxlecount integer,
  entime timestamp(6),
  entolllaneid text,
  entollstationid text,
  entollstationname text,
  envehicleclass integer,
  envehicleid text,
  envehicletype integer,
  enweight bigint,
  extime timestamp(6) NOT NULL,
  extolllaneid text,
  extollstationid text,
  extollstationname text,
  exvehicleclass integer,
  exvehicleid text,
  exvehicletype integer,
  exweight bigint,
  trailpoints text[] NOT NULL,
  trailtype integer,
  point_count integer NOT NULL,
  version_reason varchar(32) NOT NULL,
  source_watermark timestamp(6),
  job_version varchar(64) NOT NULL,
  dictionary_version bigint NOT NULL,
  content_hash varchar(64) NOT NULL,
  created_at timestamp(6) NOT NULL DEFAULT now(),
  CONSTRAINT zdata_trail_fitting_version_pk PRIMARY KEY(trajectory_id,version_no,extime),
  CONSTRAINT zdata_trail_fitting_version_uuid_uq UNIQUE(version_uuid,extime)
) PARTITION BY RANGE(extime) (
  PARTITION p_default VALUES LESS THAN (MAXVALUE)
);
CREATE INDEX IF NOT EXISTS idx_trail_version_plate_time
  ON jl_data01.zdata_trail_fitting_version(envehicleid,extime DESC);
COMMENT ON TABLE jl_data01.zdata_trail_fitting_version IS 'Immutable version history for fitted vehicle trails; latest compatibility row remains in zdata_trail_fitting';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.trajectory_id IS 'Stable logical trip identity (same value as legacy cid)';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.version_uuid IS 'Deterministic unique UUID for this immutable version';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.content_hash IS 'Canonical SHA-256 fingerprint; replay with same version key but different hash fails';

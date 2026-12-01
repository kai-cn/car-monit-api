-- openGauss 6.x proposed version model. Validate partition/constraint/ON CONFLICT/text[] syntax on target minor release.
-- Unpartitioned registry guarantees global version_uuid uniqueness and one version_no per trajectory.
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_version_uuid_registry (
  version_uuid varchar(64) NOT NULL PRIMARY KEY,
  trajectory_id varchar(64) NOT NULL,
  version_no bigint NOT NULL,
  extime timestamp(6) NOT NULL,
  content_hash varchar(64) NOT NULL,
  created_at timestamp(6) NOT NULL DEFAULT now(),
  CONSTRAINT zdata_trail_version_registry_trajectory_uq UNIQUE(trajectory_id,version_no)
);
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_version (
  trajectory_id varchar(64) NOT NULL,
  version_uuid varchar(64) NOT NULL,
  version_no bigint NOT NULL,
  supersedes_version_uuid varchar(64),
  cid varchar(100) NOT NULL,
  plate_key varchar(255) NOT NULL,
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
CREATE INDEX IF NOT EXISTS idx_trail_version_plate_time ON jl_data01.zdata_trail_fitting_version(plate_key,extime DESC);
COMMENT ON TABLE jl_data01.zdata_trail_version_uuid_registry IS 'Unpartitioned registry enforces globally unique version_uuid and one version number per trajectory';
COMMENT ON TABLE jl_data01.zdata_trail_fitting_version IS 'Immutable trajectory version history; legacy zdata_trail_fitting remains latest compatibility table';
COMMENT ON COLUMN jl_data01.zdata_trail_fitting_version.trailpoints IS 'openGauss text[]; each element is one JSON point string';

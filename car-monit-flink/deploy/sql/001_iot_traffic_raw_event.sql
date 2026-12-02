-- openGauss 6.x range-partitioned raw landing. Validate DDL on target minor release.
-- p_default is a safety net only; production must create/split daily or monthly partitions and monitor default-partition growth.
CREATE TABLE IF NOT EXISTS jl_data01.iot_traffic_raw_event (
  event_day date NOT NULL,
  event_id varchar(160) NOT NULL,
  source_system varchar(64) NOT NULL,
  source_type varchar(64) NOT NULL,
  source_table varchar(128),
  source_key varchar(160),
  plate_key varchar(64),
  event_time timestamp(6) NOT NULL,
  raw_payload text NOT NULL,
  created_at timestamp(6) NOT NULL DEFAULT now(),
  CONSTRAINT iot_traffic_raw_event_pk PRIMARY KEY(event_day,source_system,event_id)
) PARTITION BY RANGE(event_day) (
  PARTITION p_default VALUES LESS THAN (MAXVALUE)
);
COMMENT ON TABLE jl_data01.iot_traffic_raw_event IS 'IoTDA unified raw-event archive; full source payloads retained for replay and reconciliation';
COMMENT ON COLUMN jl_data01.iot_traffic_raw_event.source_table IS 'Physical source table resolved from stateType; ServiceAreaCapture remains UNMAPPED until its IoTDA contract is confirmed (ods_cxzt_fwqclls is only a candidate)';

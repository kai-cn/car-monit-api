-- openGauss 6.x / Huawei GaussDB compatibility: validate partition syntax on the target cluster before production rollout.
CREATE TABLE IF NOT EXISTS jl_data01.iot_traffic_raw_event (
  event_day date NOT NULL,
  event_id varchar(160) NOT NULL,
  source_type varchar(64) NOT NULL,
  source_table varchar(128),
  source_key varchar(160),
  plate_key varchar(64),
  event_time timestamp(6) NOT NULL,
  raw_payload text NOT NULL,
  created_at timestamp(6) NOT NULL DEFAULT now(),
  CONSTRAINT iot_traffic_raw_event_pk PRIMARY KEY(event_day,event_id)
) PARTITION BY RANGE(event_day);
CREATE TABLE IF NOT EXISTS jl_data01.iot_traffic_raw_event_default PARTITION OF jl_data01.iot_traffic_raw_event DEFAULT;
COMMENT ON TABLE jl_data01.iot_traffic_raw_event IS 'IoTDA unified raw-event replay landing; GaussDB is source-of-record for original payloads';

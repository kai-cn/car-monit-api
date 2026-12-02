-- Malformed Kafka payload quarantine. Valid parsed events use iot_traffic_raw_event.
CREATE TABLE IF NOT EXISTS jl_data01.iot_traffic_raw_message_quarantine (
  message_hash varchar(64) NOT NULL PRIMARY KEY,
  raw_payload text NOT NULL,
  reason varchar(128) NOT NULL,
  received_at timestamp(6) NOT NULL DEFAULT now()
);
COMMENT ON TABLE jl_data01.iot_traffic_raw_message_quarantine IS 'Unparsed Kafka raw messages retained for audit and replay';

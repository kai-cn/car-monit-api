-- Staging-only idempotency ledger for the opt-in Kafka simulator -> physical source-table sink.
-- Apply only in the isolated E2E/staging database before setting SIMULATOR_SOURCE_TABLE_SINK_ENABLED=true.
CREATE TABLE IF NOT EXISTS jl_data01.iot_simulator_source_write_ledger (
    source_system varchar(128) NOT NULL,
    state_type varchar(128) NOT NULL,
    event_id varchar(256) NOT NULL,
    source_table varchar(128) NOT NULL,
    created_at timestamp(6) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT iot_simulator_source_write_ledger_pk
        PRIMARY KEY (source_system, state_type, event_id)
);

COMMENT ON TABLE jl_data01.iot_simulator_source_write_ledger IS
    'Staging-only idempotency ledger for Kafka simulator writes into physical traffic source tables';

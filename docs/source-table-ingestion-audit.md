# Source-table ingestion audit (car-monit-backend)

Date: 2026-12-02  
Audited repository: `kai-cn/car-monit-backend`, branch `master`  
Purpose: establish whether the existing backend Kafka consumers already populate the seven confirmed traffic source tables, before adding a second writer in Flink.

## Findings

1. The backend Kafka consumer package contains four relevant classes: `SnapshotFlowKafkaConsumerV2`, `SnapshotFlowKafkaConsumer`, `DebeziumSnapshotFlowKafkaConsumer`, and `DebeziumReadonlyKafkaConsumer`.
2. `SnapshotFlowKafkaConsumerV2` is the only one of these with an active `@KafkaListener`. It subscribes to `ods-rt-szdn-snapshot-flow`, parses the legacy `{operationType,data}` envelope into `OdsRtSzdnSnapshotFlowAddcode`, and writes the gantry snapshot-flow data through `ShardingSnapshotFlowMapper.batchInsert(...)` (with a service fallback). It also writes `SnapshotFlowDocument` records to Elasticsearch and handles DELETE through the snapshot-flow service.
3. `SnapshotFlowKafkaConsumer` has its `@KafkaListener` commented out. The two Debezium consumer classes also have their listener annotations commented out in the inspected source. They are not evidence of active ingestion in the checked branch.
4. `OdsLwzxsfsjFeeRecords01ServiceImpl` exposes ordinary CRUD/service methods for fee records; it is not a Kafka ingestion consumer. The inspected consumer package contains no equivalent active consumers for FeeRecord, FeeStationEnter, FeeStationExit, BorderWeighingCapture, ProvCapture, StationCapture, or ServiceAreaCapture.
5. Therefore, the checked backend source proves only the legacy gantry snapshot-flow ingestion path. It does **not** prove that the other six confirmed source tables are populated by the same pipeline. External IoTDA rules, CDC connectors, scheduled jobs, or other deployments may exist outside this repository and must be checked separately.

## Impact on Flink implementation and E2E acceptance

- `iot_traffic_raw_event` is a unified raw archive; writing an event there must not be counted as writing the corresponding business source table.
- The simulator currently emits the unified Flink event contract to `device-raw-data`. It does not, by itself, populate the seven original source tables.
- Do not add a competing Flink JDBC writer until ownership is decided. Two active writers to the same business table can create duplicate/ordering conflicts, especially around UPDATE/DELETE and ES CDC.
- Preferred integration order: (A) identify the production owner for each original source table and preserve it as the authoritative writer while Flink consumes the corresponding event stream; (B) if no writer exists, implement a dedicated, schema-verified source-table sink per confirmed source type, with source-key idempotency and explicit UPDATE/DELETE semantics. Do not map ServiceAreaCapture to `ods_cxzt_fwqlls` until a real IoTDA payload contract confirms it.
- Before claiming the requested source-table simulation is complete, E2E must compare simulator run IDs/source keys against each physical source table, not only against `iot_traffic_raw_event`.

## Evidence paths

- `ruoyi-system/src/main/java/com/ruoyi/base/kafka/consumer/SnapshotFlowKafkaConsumerV2.java`
- `ruoyi-system/src/main/java/com/ruoyi/base/kafka/consumer/SnapshotFlowKafkaConsumer.java`
- `ruoyi-system/src/main/java/com/ruoyi/base/kafka/consumer/DebeziumSnapshotFlowKafkaConsumer.java`
- `ruoyi-system/src/main/java/com/ruoyi/base/kafka/consumer/DebeziumReadonlyKafkaConsumer.java`
- `ruoyi-system/src/main/java/com/ruoyi/base/service/impl/OdsLwzxsfsjFeeRecords01ServiceImpl.java`

This audit is limited to the inspected public repository branch and does not assert that no external producer or database-side ingestion process exists.


## Follow-up implementation note (2026-12-02)

The Flink branch now contains an opt-in `SimulatorSourceTableSink` for isolated staging only. It writes the seven confirmed source event families from `IOTDA_SIMULATOR` messages and uses `iot_simulator_source_write_ledger` for replay idempotency. It is disabled by default and requires explicit staging mode/acknowledgement environment variables. This closes the simulator-vs-physical-source-table gap for a controlled E2E environment; it does **not** establish or replace production ingestion ownership for real IoTDA traffic. `ServiceAreaCapture` remains excluded pending payload/rule confirmation.

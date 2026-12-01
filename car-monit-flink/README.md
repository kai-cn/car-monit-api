# car-monit-flink

独立部署的 Flink 轨迹计算服务；不作为 Spring Boot API 的运行时依赖。Java 8 / Flink 1.13.2 与当前 API 仓库版本对齐。

## Data flow

IoTDA / simulator -> Kafka `device-raw-data` -> Flink -> (1) `jl_data01.iot_traffic_raw_event` raw replay landing, (2) `jl_data01.zdata_trail_fitting` fitted trips, (3) Redis live snapshot (`trail:live:plate:{plateKey}:active`, TTL 604800s). Parse failures and aggregate overflows are published to `trail-invalid-dlq`.

## Run

Build: `mvn -f car-monit-flink/pom.xml clean verify`. Set environment variables from `src/main/resources/application-example.env` using secrets, set durable `FLINK_CHECKPOINT_URI`, then submit `target/car-monit-flink-1.0.0.jar` to Flink. The cluster must run Flink 1.13.2 and have matching `flink-connector-kafka_2.11` and `flink-statebackend-rocksdb_2.11` jars installed in its `lib` directory (these dependencies are provided at build time). Run `com.ruoyi.vehicle.flink.TrafficSimulatorProducer` with `SIM_VEHICLES` and `SIM_LOOPS`; `scripts/generate-load.ps1 -Vehicles 1000000` emits approximately 20 million events.

## Correctness decisions and open gates

* `zdata_trail_tracks` is obsolete. No writes target that table.
* A `zdata_trail_fitting` row is emitted only when entry and exit evidence exists. Captures alone remain in raw landing and Redis live state; no fabricated exit time is written to the extime-partitioned fitting table.
* `trailpoints` is a GaussDB `text[]`; each array item is one JSON string. The sink maps only the existing columns.
* Fee plate suffix `_0` remains in `plateRaw` but is removed from default cross-source `plateKey`. Business must confirm whether color belongs in identity before production.
* ServiceAreaCapture has no authoritative source table/field mapping in supplied material. Simulator coverage exists; production mapping is blocked pending schema.
* Supplied fitting DDL has no declared unique constraint for `cid`. JDBC uses deterministic cid and update-then-insert; concurrent live/backfill writers can race. Do not run them concurrently until database-enforced uniqueness/serialization is approved.
* Flink checkpointing protects Kafka offsets and Flink state. JDBC/Redis sinks are at-least-once; DB replay is tolerated by deterministic cid and Redis uses version comparison. This is not end-to-end exactly-once.
* `org.postgresql.Driver` is a default only. Validate approved Huawei GaussDB/openGauss JDBC driver, `text[]` binding, partition DDL, and `ON CONFLICT` behavior against exact production server build.
* Redis dictionary broadcast and historical backfill are not implemented. CDC UPDATE/DELETE correction/retraction is not implemented; current model treats source messages as append-only observations. The periodic timer re-emits state; it is not a substitute for a bounded 60-second pending-event retry queue.

## Production rollout gates

1. Confirm Kafka topic/ACL/retention and IoTDA event contract.
2. Confirm actual DDL, primary keys, partitions, driver and schema for source tables and `zdata_trail_fitting`.
3. Confirm plate-color identity, ProvCapture timestamp precedence, ServiceAreaCapture mapping, direction semantics, and completeness rules.
4. Validate isolated Kafka/GaussDB/Redis integration, row counts and each `trailpoints` JSON element; run checkpoint kill/recovery and duplicate replay.
5. Shadow-run and compare against existing fitting rows before production cutover.

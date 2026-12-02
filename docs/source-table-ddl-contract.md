# Seven traffic source-table DDL contract

Date: 2026-12-02  
DDL source: repository root `5.表结构说明` on `iot-flink-gpt`  
Schema: `jl_data01`

This document records the physical source-table contracts used by the simulator and prevents treating the canonical Kafka envelope as a physical-table row. Names and case below are copied from the checked DDL. PostgreSQL/openGauss folds unquoted identifiers to lowercase, but quoted mixed-case columns remain case-sensitive.

## Table contract matrix

| Event | Physical table | Primary key / identity | Physical event-time column | Minimum useful simulator payload fields |
|---|---|---|---|---|
| GantryCapture | `ods_rt_szdn_snapshot_flow_addcode` | `big_id varchar(50) NOT NULL`, PK | `snapshottime timestamp` | `big_id,datasource,deviceid,gantrycode,roadcode,sectioncode,deviceip,snapshottime,snapshottimeunix,platenumber` |
| BorderWeighingCapture | `ods_szdn_province_border_vehicle_weight_newstructure` | No PK in supplied DDL; use `datauuid` as source identity, not a declared unique key | `checkTime timestamp` | `dataSource,dataType,plateNo,siteId,location,vehicleWeight,limitWeight,axleNum,checkTime,checkTimeUnix,datauuid` |
| ProvCapture | `ods_rt_szdn_snapshot_flow_provcapture_addcode` | `big_id int8` sequence default; `guid` / `datauuid` are business identity candidates | `headcapturetime`, `sidecapturetime`, `tailcapturetime` | `deviceip,guid,headcapturetime,tailcapturetime,sidecapturetime,tailplatenumber,platenumber,datasource` |
| StationCapture | `ods_rt_szdn_snapshot_flow_stationcapture_addcode` | `big_id int8` sequence default; no PK declared | `snapshottime timestamp` | `datasource,deviceid,deviceip,tollcode,tollname,snapshottime,snapshottimeunix,receivedtime,platenumber,datauuid` |
| FeeRecord | `ods_lwzxsfsj_fee_records_01` | `big_id varchar(50) NOT NULL`; supplied DDL excerpt has no PK constraint | `transtime timestamp` | `big_id,vehicleplate,transtime,gantryid,entime,passid,transno,transtype,fee,payfee` |
| FeeStationEnter | `ods_lwzxsfsj_fee_station_enter_01` | `big_id int8` sequence default; no PK declared | `entime timestamp` | `id,passid,cardid,entime,entollstationid,entolllaneid,identifyvehicleid,vehicleid,enaxlecount,enweight,receivetime,load_time` |
| FeeStationExit | `ods_lwzxsfsj_fee_station_exit_01` | `big_id varchar(50) NOT NULL`, PK | `extime timestamp` | `big_id,id,passid,entime,extime,entollstationid,extollstationid,envehicleid,exvehicleid,fee,payfee,transfee` |

## Confirmed simulator corrections

- Border weighing payload now uses the real `datauuid` column rather than inventing `big_id`; it includes the mixed-case physical fields `dataSource`, `dataType`, `plateNo`, `siteId`, `checkTime`, `vehicleWeight`, `limitWeight`, and `axleNum`.
- Fee-station-enter payload now includes its actual `id`, `passid`, `cardid`, `vehicleid`, `identifyvehicleid`, `entime`, station/lane IDs and receive/load times. The DB sequence still owns `big_id`.
- Fee-station-exit payload includes its actual `big_id` and exit/entry fields, plus fee amounts and receive/load times.
- Service-area candidate table `ods_cxzt_fwqclls` exists and its columns match the simulator's `plateno,crosstime,datauuid,servicename,devicename,ipaddress,vehicletype,axles,load_time` shape. It remains a candidate only: the trajectory spec explicitly says the IoTDA ServiceAreaCapture physical source mapping is unconfirmed. Do not activate this mapping until the actual IoTDA message/rule is verified.

## Write-path safety rules

1. The canonical Kafka envelope (`eventId`, `sourceKey`, `plateKey`, `eventTime`, `payload`) is not itself the row schema of any physical source table.
2. Never use `sourceKey` as a substitute for a target table's `big_id` without validating its type, width, generation rule and uniqueness. In particular, FeeStationEnter uses a database sequence for `big_id`; BorderWeighing uses `datauuid`; ProvCapture/StationCapture also have sequence-backed `big_id`.
3. Several tables have no declared primary/unique constraint in the supplied DDL. A JDBC sink cannot claim idempotency based on a column that is not constrained. If a Flink-owned writer is approved, create a transactionally maintained ingestion ledger keyed by `(source_system,state_type,event_id)` and commit ledger + source-row insert in one DB transaction.
4. Do not enable a second production writer until the authoritative owner for each table (IoTDA rule, existing consumer, CDC, or Flink) has been established. For staging simulation, isolate with a dedicated schema/database or explicit opt-in flag and never point the simulator writer at production.
5. Validate the actual target catalog via `DatabaseMetaData` before building prepared statements. Reject unknown columns, missing required columns, invalid numeric/timestamp conversions, and any event type without an explicit mapping. Do not dynamically concatenate payload keys into SQL.
6. The current Kafka simulator only publishes to Kafka. It does not directly populate these physical source tables. End-to-end acceptance must independently reconcile simulator run/source keys to each original table, not only to `iot_traffic_raw_event`.

## Remaining schema questions

- The supplied DDL has no unique constraint on the border-weighing `datauuid`, ProvCapture `guid`, StationCapture `datauuid`, FeeRecord `big_id`, or FeeStationEnter `id/passid` (verify full production catalog before relying on this). Some source IDs may be unique in upstream business logic but that is not enforced by the excerpt.
- The backend repository audit found an active Kafka consumer only for the legacy gantry snapshot-flow topic. It does not establish the owner of the other six tables outside that repository.
- The service-area candidate table is not confirmed as the actual IoTDA source for ServiceAreaCapture.

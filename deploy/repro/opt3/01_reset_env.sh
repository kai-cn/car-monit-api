#!/usr/bin/env bash
# 干净重置：jl_data01（legacy29→去dim→v3）+ ctl + 补齐路段 + publication/slot + Kafka/ES/checkpoint 清空
set -uo pipefail
cd "$(dirname "$0")/../../.."
export PATH="$PATH"
export PGPASSWORD=pg-test-2026
PSQL="psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1"
mkdir -p /workspace/.local/logs
$PSQL -q -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='traffic' AND pid<>pg_backend_pid() AND (backend_type LIKE '%walsender%' OR query LIKE '%pg_logical_slot_get%' OR query LIKE '%START_REPLICATION%');" >/dev/null 2>&1
sleep 1
$PSQL -q -c "DROP PUBLICATION IF EXISTS search_sync_v2_pub;" 2>/dev/null
$PSQL -q -c "SELECT pg_drop_replication_slot('car_monit_search_sync_v2') WHERE EXISTS (SELECT 1 FROM pg_replication_slots WHERE slot_name='car_monit_search_sync_v2');" >/dev/null 2>&1
bash deploy/repro/20261230/init_jl29.sh > /workspace/.local/logs/init_jl29.log 2>&1 || { echo "init_jl29 failed"; tail -10 /workspace/.local/logs/init_jl29.log; exit 1; }
$PSQL -q -c "CREATE SCHEMA IF NOT EXISTS ctl;" >/dev/null
$PSQL -q -f deploy/sql/unified-platform/ctl/V1__baseline.sql >/dev/null 2>&1
$PSQL -q -f deploy/repro/dim_plate_color.sql >/dev/null 2>&1
$PSQL -q -f deploy/repro/opt3/sql/10-seed-missing-sections.sql >/dev/null
$PSQL -q -c "CREATE PUBLICATION search_sync_v2_pub FOR TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode, jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode, jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode, jl_data01.ods_cxzt_fwqclls, jl_data01.ods_szdn_province_border_vehicle_weight_newstructure, jl_data01.ods_lwzxsfsj_fee_records_01, jl_data01.ods_lwzxsfsj_fee_station_enter_01, jl_data01.ods_lwzxsfsj_fee_station_exit_01;" >/dev/null
$PSQL -q -c "SELECT pg_create_logical_replication_slot('car_monit_search_sync_v2','pgoutput');" >/dev/null
for t in device-raw-data search-sync-v2-flow search-sync-v2-fee search-sync-v2-trail search-sync-v2-dlq traffic.raw.v1; do
  docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --delete --topic "$t" >/dev/null 2>&1
done
sleep 2
docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --create --topic device-raw-data --partitions 4 --replication-factor 1 >/dev/null 2>&1
for t in search-sync-v2-flow search-sync-v2-fee search-sync-v2-trail traffic.raw.v1; do docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --create --topic $t --partitions 4 --replication-factor 1 >/dev/null 2>&1; done
docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --create --topic search-sync-v2-dlq --partitions 1 --replication-factor 1 >/dev/null 2>&1
curl -s -m 15 -X DELETE "http://127.0.0.1:9200/snapshot-flow-v2-*,fee-records-v2-*,trail-fitting-v2-*" >/dev/null
curl -s -m 10 -X PUT "http://127.0.0.1:9200/*/_settings" -H 'Content-Type: application/json' -d '{"index.number_of_replicas":0}' >/dev/null
rm -rf /workspace/.local/flink-ckpt/* /workspace/.local/cdc/* 2>/dev/null
rm -f /workspace/.local/logs/*.log
$PSQL -q -f deploy/sql/opt3/00_comments_backfill.sql >/dev/null
echo "RESET DONE"
$PSQL -Atc "select count(*) from jl_data01.ods_szdn_section; select count(*) from information_schema.tables where table_schema='jl_data01' and table_type='BASE TABLE'; select count(*) from jl_data01.zdata_trail_fitting;"

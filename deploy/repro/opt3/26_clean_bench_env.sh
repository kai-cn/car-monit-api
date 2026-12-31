#!/usr/bin/env bash
# 清理 produce 压测产生的非 legacy 数据，把 PG 轨迹/ODS/anchor/patch/outbox 清回基线，
# 并重置 Kafka device-raw-data topic（4 分区、offset 归 0）与 Redis trail:live:* 缓存。
# 用法：bash deploy/repro/opt3/26_clean_bench_env.sh
set -euo pipefail

export PGPASSWORD=pg-test-2026
PSQL="psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1"

# 先确保 4 个非 legacy 轨迹分区存在（测试或旧脚本可能删过）
$PSQL <<'SQL'
DO $$
BEGIN
  PERFORM jl_data01.ensure_trail_partition_month('2026-11-01'::date);
  PERFORM jl_data01.ensure_trail_partition_month('2026-12-01'::date);
  PERFORM jl_data01.ensure_trail_partition_month('2027-01-01'::date);
END $$;
SQL

TRUNC_SQL=$(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -At -c "
SELECT 'TRUNCATE TABLE jl_data01.' || c.relname || ';' FROM pg_class c
JOIN pg_inherits i ON c.oid = i.inhrelid
WHERE i.inhparent = 'jl_data01.zdata_trail_fitting'::regclass
  AND c.relname NOT LIKE 'zdata_trail_fitting_v3_p202509'
  AND c.relname NOT LIKE 'zdata_trail_fitting_v3_p202510'
  AND c.relname NOT LIKE 'zdata_trail_fitting_v3_p202511';")

$PSQL <<SQL
SET maintenance_work_mem='512MB';
TRUNCATE TABLE
  jl_data01.ods_rt_szdn_snapshot_flow_addcode,
  jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode,
  jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext,
  jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode,
  jl_data01.ods_lwzxsfsj_fee_records_01,
  jl_data01.ods_lwzxsfsj_fee_records_01_ext,
  jl_data01.ods_lwzxsfsj_fee_station_enter_01,
  jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext,
  jl_data01.ods_lwzxsfsj_fee_station_exit_01,
  jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext,
  jl_data01.ods_szdn_province_border_vehicle_weight_newstructure,
  jl_data01.ods_cxzt_fwqclls,
  jl_data01.zdata_trail_cid_anchor,
  jl_data01.zdata_trail_fitting_patch,
  jl_data01.search_sync_outbox
RESTART IDENTITY CASCADE;
$TRUNC_SQL
ANALYZE jl_data01.zdata_trail_fitting;
SELECT pg_stat_statements_reset();
SQL

TRAIL_CNT=$(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -At -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting")
echo "trail_count after clean = ${TRAIL_CNT}"

docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --delete --topic device-raw-data >/dev/null 2>&1 || true
for i in $(seq 1 20); do
  if ! docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --list 2>/dev/null | grep -qx 'device-raw-data'; then
    break
  fi
  sleep 1
done
docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --create --topic device-raw-data --partitions 4 --replication-factor 1
docker exec cmt-kafka /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server 127.0.0.1:9092 --topic device-raw-data
docker exec redis-single sh -c "redis-cli --scan --pattern 'trail:live:*' | xargs -r -n 2000 redis-cli del" >/dev/null || true
echo "clean done."

#!/usr/bin/env bash
# ============================================================================
# opt2 剩余项实机复现脚本：变更注入模拟器 + 真实 ES 回填/对账/实时同步
#
# 前置：
#   00_start_containers.sh + 01_rebuild_db.sh（traffic.jl_data01 已落地 opt2）
#   50_fullchain_opt2_e2e.sh（已跑通 Kafka→Flink→opt2→OutboxRelay→Kafka）
#   docker 已加载 docker.elastic.co/elasticsearch/elasticsearch:7.17.28
#   /tmp/flink-tools.cp 已由 mvn -pl flink-trail-tools dependency:build-classpath 生成
# 隔离：变更注入落在 opt2_mut schema；ES 回填/对账读 jl_data01。
# 证据：默认输出到 docs/flink/evidence/20261226-opt2-complete
# ============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLINK_ROOT="$REPO_ROOT/car-monit-flink"
EV="${OUT_DIR:-$REPO_ROOT/docs/flink/evidence/20261226-opt2-complete}"
PG_URL="${PG_URL:-jdbc:postgresql://127.0.0.1:5433/traffic}"
PG_USER="${PG_USER:-postgres}"
PG_PASS="${PG_PASS:-pg-test-2026}"
KAFKA_BOOTSTRAP="${KAFKA_BOOTSTRAP:-127.0.0.1:9092}"
ES="${ES:-http://127.0.0.1:9200}"
JAVA_HOME="${JAVA_HOME:-/opt/jdks/jdk21}"
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH" PGPASSWORD="$PG_PASS"
mkdir -p "$EV/logs" "$EV/scripts"
cp "$REPO_ROOT"/deploy/repro/*.sh "$REPO_ROOT"/deploy/repro/*.py "$EV/scripts/" 2>/dev/null || true

# 1) 启动单节点 ES 7.17（若未运行）
if ! docker ps --format '{{.Names}}' | grep -q '^cmt-es$'; then
  docker run -d --name cmt-es --network host \
    -e discovery.type=single-node -e xpack.security.enabled=false \
    -e ES_JAVA_OPTS='-Xms512m -Xmx512m' \
    docker.elastic.co/elasticsearch/elasticsearch:7.17.28
  for i in $(seq 1 40); do
    curl -s -o /dev/null -w "%{http_code}" "$ES/" 2>/dev/null | grep -q 200 && break
    sleep 2
  done
fi

cd "$FLINK_ROOT"
mvn -q -pl flink-trail-tools -am test-compile
CP="$(ls -d */target/classes | tr '\n' ':')$(cat /tmp/flink-tools.cp)"

# 2) 建立 opt2_mut 隔离 schema 并灌入当前时间窗口样本，供变更模拟器命中
psql -h 127.0.0.1 -p 5433 -U "$PG_USER" -d traffic -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS opt2_mut CASCADE;
CREATE SCHEMA opt2_mut;
DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT table_name FROM information_schema.tables WHERE table_schema='jl_data01' LOOP
    EXECUTE format('CREATE TABLE opt2_mut.%I (LIKE jl_data01.%I INCLUDING ALL)', t, t);
  END LOOP;
END $$;
INSERT INTO opt2_mut.dim_gantry SELECT * FROM jl_data01.dim_gantry;
INSERT INTO opt2_mut.dim_road SELECT * FROM jl_data01.dim_road;
INSERT INTO opt2_mut.dim_section SELECT * FROM jl_data01.dim_section;
INSERT INTO opt2_mut.dim_toll SELECT * FROM jl_data01.dim_toll;
INSERT INTO opt2_mut.dim_org SELECT * FROM jl_data01.dim_org;
INSERT INTO opt2_mut.dim_obu SELECT * FROM jl_data01.dim_obu;
INSERT INTO opt2_mut.dim_service_area SELECT * FROM jl_data01.dim_service_area;
INSERT INTO opt2_mut.dim_location SELECT * FROM jl_data01.dim_location;
INSERT INTO opt2_mut.opt2_code_map SELECT * FROM jl_data01.opt2_code_map;
CREATE TABLE opt2_mut.sim_change_log (
  id bigserial primary key, table_name text not null, pk text not null,
  op text not null, detail jsonb, created_at timestamptz default now());
INSERT INTO opt2_mut.ods_rt_szdn_snapshot_flow_addcode
  (big_id, snapshottime, plate, plate_color, datauuid, datasource, gantry_id)
  SELECT row_number() OVER () + 900000000000000000, now() - (row_number() OVER () || ' minutes')::interval,
         plate, plate_color, datauuid, 1, gantry_id
  FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode LIMIT 30;
INSERT INTO opt2_mut.ods_lwzxsfsj_fee_records_01
  (big_id, transtime, plate, plate_color, fee, pay_fee, discount_fee, trans_fee, cid)
  SELECT row_number() OVER () + 900000000000100000, now() - (row_number() OVER () || ' minutes')::interval,
         plate, plate_color, fee, pay_fee, discount_fee, trans_fee, cid
  FROM jl_data01.ods_lwzxsfsj_fee_records_01 LIMIT 30;
INSERT INTO opt2_mut.zdata_trail_fitting
  (big_id, cid, entime, extime, en_station_id, ex_station_id, en_lane_id, ex_lane_id,
   en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type, en_axle_count,
   en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin)
  SELECT row_number() OVER () + 900000000000200000, cid,
         now() - (row_number() OVER () || ' minutes')::interval - interval '3 minutes',
         now() - (row_number() OVER () || ' minutes')::interval,
         en_station_id, ex_station_id, en_lane_id, ex_lane_id,
         en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type, en_axle_count,
         en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin
  FROM jl_data01.zdata_trail_fitting WHERE point_count > 0 LIMIT 30;
SQL

# 3) opt2 变更注入（6 类变更 + 同事务写 smallint 码表 Outbox）
java -Xmx1g -cp "$CP" com.ruoyi.flink.simulator.SimulatorCli mutate \
  --mode=mutate --opt2=true --allow-mutations=true \
  --jdbc-url="$PG_URL?currentSchema=opt2_mut&stringtype=unspecified" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema=opt2_mut \
  --tables=gantry,fee,trail --total=60 --rate=30 --batch=10 --hot-days=7 --seed=20261226 \
  > "$EV/logs/mutation-opt2.log" 2>&1
tail -3 "$EV/logs/mutation-opt2.log"
psql -h 127.0.0.1 -p 5433 -U "$PG_USER" -d traffic -c "select op, count(*) from opt2_mut.sim_change_log group by 1 order by 1"

# 4) 变更产生的 Outbox → Kafka
timeout 25 java -Xmx1g -cp "$CP" com.ruoyi.flink.cdc.CdcCaptureMain \
  --mode=outbox --bootstrap-servers="$KAFKA_BOOTSTRAP" \
  --jdbc-url="$PG_URL?currentSchema=opt2_mut&stringtype=unspecified" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema=opt2_mut --batch=200 \
  > "$EV/logs/mutation-outbox-relay.log" 2>&1 || true
grep "Outbox relay 发送" "$EV/logs/mutation-outbox-relay.log" | tail -2
psql -h 127.0.0.1 -p 5433 -U "$PG_USER" -d traffic -c "select status, count(*) from opt2_mut.search_sync_outbox group by 1 order by 1"

# 5) ES 模板与月索引
java -Xmx1g -cp "$CP" com.ruoyi.flink.tools.ToolCli es-admin \
  --es="$ES" --templates=deploy/es --months=1 > "$EV/logs/es-admin.log" 2>&1
tail -4 "$EV/logs/es-admin.log"

# 6) 从 opt2 表回填 ES（trail / snapshot / fee）
for tbl in trail snapshot fee; do
  java -Xmx1g -cp "$CP" com.ruoyi.flink.tools.ToolCli es-backfill \
    --es="$ES" --jdbc-url="$PG_URL?currentSchema=jl_data01&stringtype=unspecified" \
    --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema=jl_data01 \
    --table="$tbl" --from=2025-09-01 --to=2025-11-30 --chunk-days=90 --batch=500 \
    --error-file="$EV/logs/es-backfill-errors.ndjson" > "$EV/logs/es-backfill-$tbl.log" 2>&1
  grep "回灌完成" "$EV/logs/es-backfill-$tbl.log" | tail -1
done

# ES 默认 refresh_interval=5s，等索引刷新后再对账
sleep 7

# 7) DB ↔ ES 数量与抽样对账
for tbl in trail snapshot fee; do
  java -Xmx1g -cp "$CP" com.ruoyi.flink.tools.ToolCli consistency \
    --mode=count --table="$tbl" --from=2025-09-01 --to=2025-12-01 --es="$ES" \
    --jdbc-url="$PG_URL?currentSchema=jl_data01&stringtype=unspecified" \
    --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema=jl_data01 \
    > "$EV/logs/consistency-count-$tbl.log" 2>&1
  echo "consistency[$tbl]=$?"; tail -1 "$EV/logs/consistency-count-$tbl.log"
done
java -Xmx1g -cp "$CP" com.ruoyi.flink.tools.ToolCli consistency \
  --mode=sample --table=trail --samples=100 --from=2025-09-01 --to=2025-12-01 --es="$ES" \
  --jdbc-url="$PG_URL?currentSchema=jl_data01&stringtype=unspecified" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema=jl_data01 \
  > "$EV/logs/consistency-sample.log" 2>&1
echo "consistency[trail:sample]=$?"; tail -1 "$EV/logs/consistency-sample.log"

# 8) 实时 ES 同步作业消费 Kafka Outbox 事件（45s 后停止，Flink 流作业常驻）
timeout 45 java -Xmx1g -cp "$CP" com.ruoyi.flink.sync.SearchSyncJob \
  --bootstrap-servers "$KAFKA_BOOTSTRAP" --topics search-sync-v2-trail \
  --group search-sync-es-verify --es "$ES" --sink-parallelism 1 \
  > "$EV/logs/search-sync-job.log" 2>&1 || true
grep "checkpoint flush 完成" "$EV/logs/search-sync-job.log" | tail -2

echo "[51_opt2_mutation_and_es] done, evidence=$EV"

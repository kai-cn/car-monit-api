#!/usr/bin/env bash
# ============================================================================
# opt2 全链路实机复现脚本（真实 Kafka + Flink mini-cluster + 真实 PostgreSQL）
# 链路：模拟器 → 真实 Kafka → Flink(EnvelopeParser + RawOdsJdbcSink + TrailFittingJdbcSink)
#       → opt2 ODS 主表/4 张 ext/ods_raw_event_archive/zdata_trail_fitting/search_sync_outbox
#       → CDC OutboxRelay → Kafka search-sync-v2-trail
#
# 前置：00_start_containers.sh / 01_rebuild_db.sh 已执行，traffic.jl_data01 已落地 opt2 结构；
#       docker 中有 apache/kafka:3.9.1 镜像；flink-trail-* 已 mvn test-compile。
# 隔离：所有实时写入落在独立 schema opt2_e2e，不污染 jl_data01。
# 证据：默认输出到 docs/flink/evidence/20261226-opt2-fullchain
# ============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLINK_ROOT="$REPO_ROOT/car-monit-flink"
EV="${OUT_DIR:-$REPO_ROOT/docs/flink/evidence/20261226-opt2-fullchain}"
PG_URL_BASE="${PG_URL_BASE:-jdbc:postgresql://127.0.0.1:5433/traffic}"
PG_USER="${PG_USER:-postgres}"
PG_PASS="${PG_PASS:-pg-test-2026}"
KAFKA_BOOTSTRAP="${KAFKA_BOOTSTRAP:-127.0.0.1:9092}"
JAVA_HOME="${JAVA_HOME:-/opt/jdks/jdk21}"
export JAVA_HOME
export PATH="$JAVA_HOME/bin:$PATH"
export PGPASSWORD="$PG_PASS"

mkdir -p "$EV/logs" "$EV/scripts" "$EV/screenshots"
cp "$REPO_ROOT"/deploy/repro/*.sh "$REPO_ROOT"/deploy/repro/*.py "$EV/scripts/" 2>/dev/null || true

# 1) 启动单节点 KRaft Kafka（若未运行）
if ! docker ps --format '{{.Names}}' | grep -q '^cmt-kafka$'; then
  docker run -d --name cmt-kafka --network host \
    -e KAFKA_NODE_ID=1 -e KAFKA_PROCESS_ROLES=broker,controller \
    -e KAFKA_CONTROLLER_QUORUM_VOTERS=1@127.0.0.1:9093 \
    -e KAFKA_LISTENERS=PLAINTEXT://0.0.0.0:9092,CONTROLLER://0.0.0.0:9093 \
    -e KAFKA_ADVERTISED_LISTENERS=PLAINTEXT://127.0.0.1:9092 \
    -e KAFKA_LISTENER_SECURITY_PROTOCOL_MAP=CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT \
    -e KAFKA_CONTROLLER_LISTENER_NAMES=CONTROLLER \
    -e KAFKA_INTER_BROKER_LISTENER_NAME=PLAINTEXT \
    -e KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR=1 \
    -e KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR=1 \
    -e KAFKA_TRANSACTION_STATE_LOG_MIN_ISR=1 \
    -e KAFKA_AUTO_CREATE_TOPICS_ENABLE=true \
    apache/kafka:3.9.1
  sleep 12
fi

# 2) 建临时隔离 schema（结构同 jl_data01，复制 opt2 维表与码表）
psql -h 127.0.0.1 -p 5433 -U "$PG_USER" -d traffic -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS opt2_e2e CASCADE;
CREATE SCHEMA opt2_e2e;
DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT table_name FROM information_schema.tables WHERE table_schema='jl_data01' LOOP
    EXECUTE format('CREATE TABLE opt2_e2e.%I (LIKE jl_data01.%I INCLUDING ALL)', t, t);
  END LOOP;
END $$;
INSERT INTO opt2_e2e.dim_gantry SELECT * FROM jl_data01.dim_gantry;
INSERT INTO opt2_e2e.dim_road SELECT * FROM jl_data01.dim_road;
INSERT INTO opt2_e2e.dim_section SELECT * FROM jl_data01.dim_section;
INSERT INTO opt2_e2e.dim_toll SELECT * FROM jl_data01.dim_toll;
INSERT INTO opt2_e2e.dim_org SELECT * FROM jl_data01.dim_org;
INSERT INTO opt2_e2e.dim_obu SELECT * FROM jl_data01.dim_obu;
INSERT INTO opt2_e2e.dim_service_area SELECT * FROM jl_data01.dim_service_area;
INSERT INTO opt2_e2e.dim_location SELECT * FROM jl_data01.dim_location;
INSERT INTO opt2_e2e.opt2_code_map SELECT * FROM jl_data01.opt2_code_map;
SQL

cd "$FLINK_ROOT"
mvn -q -pl flink-trail-tools -am test-compile
CP="$(ls -d */target/classes | tr '\n' ':')$(cat /tmp/flink-tools.cp)"

# 3) 播种模拟器字典并对齐 opt2 维表（保证实时编码 v2 的 location_id 命中）
java -Xmx1g -cp "$CP" com.ruoyi.flink.tools.ToolCli seed-dict \
  --jdbc-url="$PG_URL_BASE?currentSchema=opt2_e2e&stringtype=unspecified" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema=opt2_e2e --seed=20261202 \
  > "$EV/logs/seed-dict.log" 2>&1

psql -h 127.0.0.1 -p 5433 -U "$PG_USER" -d traffic -v ON_ERROR_STOP=1 <<'SQL'
TRUNCATE opt2_e2e.dim_location, opt2_e2e.dim_toll, opt2_e2e.dim_road, opt2_e2e.dim_section,
         opt2_e2e.dim_org, opt2_e2e.dim_service_area;
INSERT INTO opt2_e2e.dim_toll (toll_id, toll_code, toll_name)
  SELECT row_number() OVER (ORDER BY toll_code)::int, toll_code, toll_name
  FROM opt2_e2e.ods_szdn_toll WHERE toll_code IS NOT NULL;
INSERT INTO opt2_e2e.dim_road (road_id, road_code, road_name)
  SELECT row_number() OVER (ORDER BY road_code)::int, road_code, max(road_name)
  FROM opt2_e2e.ods_szdn_section WHERE road_code IS NOT NULL GROUP BY road_code;
INSERT INTO opt2_e2e.dim_section (section_id, section_code, section_name)
  SELECT row_number() OVER (ORDER BY section_code)::int, section_code, max(section_name)
  FROM opt2_e2e.ods_szdn_section WHERE section_code IS NOT NULL GROUP BY section_code;
INSERT INTO opt2_e2e.dim_org (org_id, org_code, org_name)
  SELECT row_number() OVER (ORDER BY org_code)::int, org_code, max(org_name)
  FROM (SELECT org_code, org_name FROM opt2_e2e.ods_szdn_section WHERE org_code IS NOT NULL
        UNION ALL SELECT org_code, org_name FROM opt2_e2e.ods_szdn_toll WHERE org_code IS NOT NULL) x
  GROUP BY org_code;
INSERT INTO opt2_e2e.dim_service_area (service_id, service_code, service_name)
  SELECT row_number() OVER (ORDER BY service_code)::int, service_code, service_name
  FROM opt2_e2e.ods_szdn_service WHERE service_code IS NOT NULL;
INSERT INTO opt2_e2e.dim_location (location_id, location_type, location_code, name,
                                   road_id, section_id, toll_id, org_id, pile_no, lon, lat)
  SELECT row_number() OVER (ORDER BY src.location_code)::int, src.ltype, src.location_code, src.name,
         r.road_id, s.section_id, t.toll_id, o.org_id, src.pile_no,
         round(src.lon*1000000)::int, round(src.lat*1000000)::int
  FROM (
    SELECT gantry_code location_code, 1::smallint ltype, gantry_name name, road_code, section_code,
           toll_code, org_code, pile_no, lon::double precision lon, lat::double precision lat
    FROM opt2_e2e.ods_szdn_gantry WHERE gantry_code IS NOT NULL
    UNION ALL
    SELECT toll_code, 2::smallint, toll_name, road_code, section_code, toll_code, org_code, pile_no,
           longitude::double precision, latitude::double precision
    FROM opt2_e2e.ods_szdn_toll WHERE toll_code IS NOT NULL
    UNION ALL
    SELECT service_code, 3::smallint, service_name, road_code, section_code, NULL, org_code, pile_no,
           longitude::double precision, latitude::double precision
    FROM opt2_e2e.ods_szdn_service WHERE service_code IS NOT NULL
  ) src
  LEFT JOIN opt2_e2e.dim_road r ON r.road_code=src.road_code
  LEFT JOIN opt2_e2e.dim_section s ON s.section_code=src.section_code
  LEFT JOIN opt2_e2e.dim_toll t ON t.toll_code=src.toll_code
  LEFT JOIN opt2_e2e.dim_org o ON o.org_code=src.org_code;
SQL

# 4) 重建干净 Kafka topic（避免 earliest 重放历史消息污染本次结果）
docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$KAFKA_BOOTSTRAP" \
  --delete --topic device-raw-data >/dev/null 2>&1 || true
sleep 2
docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$KAFKA_BOOTSTRAP" \
  --create --if-not-exists --topic device-raw-data --partitions 1 --replication-factor 1 >/dev/null
docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$KAFKA_BOOTSTRAP" \
  --create --if-not-exists --topic trail-invalid-dlq --partitions 1 --replication-factor 1 >/dev/null

# 5) 真实 Kafka → Flink → opt2 全链路 E2E（12 项校验）
java -Xmx2g -cp "$CP" com.ruoyi.flink.tools.ToolCli e2e-real \
  --kafka-bootstrap="$KAFKA_BOOTSTRAP" \
  --jdbc-url="$PG_URL_BASE?currentSchema=opt2_e2e&stringtype=unspecified" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" \
  --schema=opt2_e2e --init-db=false --duration=18 --rate=2 --drain=20 \
  --time-scale=600 --seed=20261202 \
  --group-id=flink-trail-opt2-e2e-repro --redis-enabled=false \
  --out="$EV" > "$EV/real-e2e.log" 2>&1
cat "$EV/verify-report.txt"

# 6) CDC OutboxRelay：opt2 smallint 码表 → Kafka v2 契约
timeout 25 java -Xmx1g -cp "$CP" com.ruoyi.flink.cdc.CdcCaptureMain \
  --mode=outbox --bootstrap-servers="$KAFKA_BOOTSTRAP" \
  --jdbc-url="$PG_URL_BASE?currentSchema=opt2_e2e&stringtype=unspecified" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema=opt2_e2e --batch=200 \
  > "$EV/cdc-outbox-relay.log" 2>&1 || true
psql -h 127.0.0.1 -p 5433 -U "$PG_USER" -d traffic \
  -c "SELECT status, count(*) FROM opt2_e2e.search_sync_outbox GROUP BY 1 ORDER BY 1"

# 7) opt2 目标库兼容性自检 + 真实库集成测试
java -Xmx1g -cp "$CP" com.ruoyi.flink.tools.ToolCli dbcheck \
  --jdbc-url="$PG_URL_BASE?currentSchema=jl_data01" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --opt2=true > "$EV/dbcheck-opt2.log" 2>&1
tail -10 "$EV/dbcheck-opt2.log"

mvn -q -pl flink-trail-job,flink-trail-tools -am test \
  -Dtest=TrailFittingJdbcSinkLiveIT,RawOdsJdbcSinkLiveIT,Opt2ProjectionSourceLiveIT,TrailPointBinaryCodecTest,Opt2OdsMapperTest \
  -Dpg.live=true -Dsurefire.failIfNoSpecifiedTests=false > "$EV/logs/flink-live-its.log" 2>&1
grep -E "Tests run:|PASS|BUILD" "$EV/logs/flink-live-its.log" | tail -10

echo "[50_fullchain_opt2_e2e] done, evidence=$EV"

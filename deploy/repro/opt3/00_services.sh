#!/usr/bin/env bash
# 启动精简服务栈：PG18(5433, logical) / Kafka KRaft(9092) / ES 7.17(9200) / Redis(6379)
# 适配 4vCPU / 8GiB / 256GiB 磁盘沙箱：PG shared_buffers=1GB，ES/Kafka heap 512m-1g
set -uo pipefail
PG_PASS=pg-test-2026
PGDATA_HOST=/workspace/pgdata
mkdir -p "$PGDATA_HOST" && chown 999:999 "$PGDATA_HOST" 2>/dev/null || true

if ! docker ps -a --format '{{.Names}}' | grep -qx cmt-pg18; then
  docker run -d --name cmt-pg18 -p 5433:5432 --shm-size=1g \
    -v "$PGDATA_HOST:/var/lib/postgresql" \
    -e POSTGRES_PASSWORD="$PG_PASS" -e POSTGRES_DB=traffic -e TZ=Asia/Shanghai \
    postgres:18 \
    -c shared_preload_libraries=pg_stat_statements \
    -c shared_buffers=1024MB -c work_mem=64MB -c maintenance_work_mem=512MB \
    -c effective_cache_size=3GB -c max_wal_size=4GB -c checkpoint_timeout=30min \
    -c wal_level=logical -c max_wal_senders=10 -c max_replication_slots=10 \
    -c max_parallel_maintenance_workers=2 -c max_parallel_workers_per_gather=2 \
    -c max_worker_processes=8 -c max_parallel_workers=8 \
    -c random_page_cost=1.1 -c effective_io_concurrency=200 -c synchronous_commit=off
fi
docker start cmt-pg18 >/dev/null
for i in $(seq 1 60); do PGPASSWORD=$PG_PASS psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -tAc 'select 1' >/dev/null 2>&1 && break; sleep 1; done

if ! docker ps -a --format '{{.Names}}' | grep -qx redis-single; then
  docker run -d --name redis-single --network host --memory 256m redis:7 redis-server --appendonly no --maxmemory 128mb --maxmemory-policy allkeys-lru
fi
docker start redis-single >/dev/null

if ! docker ps -a --format '{{.Names}}' | grep -qx cmt-kafka; then
  docker run -d --name cmt-kafka --network host --memory 1.5g \
    -e KAFKA_NODE_ID=1 -e KAFKA_PROCESS_ROLES=broker,controller \
    -e KAFKA_CONTROLLER_QUORUM_VOTERS=1@127.0.0.1:9093 \
    -e KAFKA_LISTENERS=PLAINTEXT://127.0.0.1:9092,CONTROLLER://127.0.0.1:9093 \
    -e KAFKA_ADVERTISED_LISTENERS=PLAINTEXT://127.0.0.1:9092 \
    -e KAFKA_LISTENER_SECURITY_PROTOCOL_MAP=CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT \
    -e KAFKA_CONTROLLER_LISTENER_NAMES=CONTROLLER \
    -e KAFKA_INTER_BROKER_LISTENER_NAME=PLAINTEXT \
    -e KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR=1 \
    -e KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR=1 \
    -e KAFKA_TRANSACTION_STATE_LOG_MIN_ISR=1 \
    -e KAFKA_AUTO_CREATE_TOPICS_ENABLE=true \
    -e KAFKA_HEAP_OPTS='-Xms512m -Xmx1g' \
    -e KAFKA_LOG_DIRS=/tmp/kraft-combined-logs \
    apache/kafka:3.9.1
fi
docker start cmt-kafka >/dev/null

if ! docker ps -a --format '{{.Names}}' | grep -qx cmt-es; then
  docker run -d --name cmt-es --network host --memory 1.5g \
    -e discovery.type=single-node -e xpack.security.enabled=false -e xpack.ml.enabled=false \
    -e ES_JAVA_OPTS='-Xms512m -Xmx512m' \
    elasticsearch:7.17.28
fi
docker start cmt-es >/dev/null

echo "waiting services..."
for i in $(seq 1 60); do curl -s -m 2 -o /dev/null http://127.0.0.1:9200/ && break; sleep 2; done
for i in $(seq 1 30); do docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --list >/dev/null 2>&1 && break; sleep 2; done
echo "PG: $(PGPASSWORD=$PG_PASS psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -tAc 'select version()' | head -1)"
echo "ES: $(curl -s -m 3 http://127.0.0.1:9200/ | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("version",{}).get("number"), d.get("cluster_name"))' 2>/dev/null)"
echo "Kafka topics: $(docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --list 2>/dev/null | tr '\n' ' ')"
echo "Redis: $(docker exec redis-single redis-cli ping)"

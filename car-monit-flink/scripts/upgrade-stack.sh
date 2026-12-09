#!/usr/bin/env bash
# ============================================================================
# 组件升级基准：栈编排（Kafka / Flink / Redis / PG19）
#
# 目的：用同一套脚本在不同组件版本之间切换，保证「同资源、同拓扑、同参数」。
#       版本只由参数决定，避免手工 docker run 造成环境漂移。
#
# 用法：
#   ./scripts/upgrade-stack.sh up   --kafka 3.7.0 --flink 1.17.2 --redis 7
#   ./scripts/upgrade-stack.sh up   --kafka 4.4.0 --flink 2.2.1  --redis 8.2
#   ./scripts/upgrade-stack.sh down
#   ./scripts/upgrade-stack.sh status
#
# 资源（与 21 号文档一致，cgroup 4 核 / 8 GiB）：
#   Kafka  -Xmx768m   Flink JM 640m   Flink TM 1792m(4 slots)   Redis 512mb   PG19 4GB shared_buffers
#
# 说明：
#   * 所有容器加入 cmt-bench 网络；容器间用服务名（kafka:29092 / pg19:5432 / redis:6379），
#     宿主机上的模拟器用 127.0.0.1:9092 / 5433 / 6379。
#   * PG19 容器由 pg19-up.sh 单独管理（数据卷跨阶段复用，不随组件切换重建）。
#   * Kafka 卷默认按版本隔离（cmt-bench-kafka-<ver>），因为 KRaft 元数据不能跨大版本降级；
#     需要复用旧卷时显式 --kafka-volume <name>。
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NET="${NET:-cmt-bench}"
KAFKA_VER="3.7.0"
FLINK_VER="1.17.2"
REDIS_VER="7"
KAFKA_VOL=""
FLINK_IMAGE=""
KAFKA_IMAGE=""
REDIS_IMAGE=""
ACTION="${1:-status}"; shift || true

while [ $# -gt 0 ]; do
  case "$1" in
    --kafka) KAFKA_VER="$2"; shift 2;;
    --flink) FLINK_VER="$2"; shift 2;;
    --redis) REDIS_VER="$2"; shift 2;;
    --kafka-volume) KAFKA_VOL="$2"; shift 2;;
    --flink-image) FLINK_IMAGE="$2"; shift 2;;
    --kafka-image) KAFKA_IMAGE="$2"; shift 2;;
    --redis-image) REDIS_IMAGE="$2"; shift 2;;
    *) echo "未知参数: $1" >&2; exit 2;;
  esac
done

case "$KAFKA_VER" in
  3.7.0) KAFKA_IMAGE="${KAFKA_IMAGE:-apache/kafka:3.7.0}";;
  4.4.0) KAFKA_IMAGE="${KAFKA_IMAGE:-docker.1ms.run/apache/kafka:4.4.0}";;
esac
case "$FLINK_VER" in
  1.17.2) FLINK_IMAGE="${FLINK_IMAGE:-flink:1.17.2-scala_2.12-java11}";;
  2.2.1)  FLINK_IMAGE="${FLINK_IMAGE:-docker.1ms.run/library/flink:2.2.1-java21}";;
esac
case "$REDIS_VER" in
  7)   REDIS_IMAGE="${REDIS_IMAGE:-redis:7-alpine}";;
  8.2) REDIS_IMAGE="${REDIS_IMAGE:-docker.1ms.run/redis:8.2}";;
esac

# Kafka 的 KRaft 元数据不能跨大版本降级（见 23 号文档 §6.2），
# 所以每个版本默认用独立卷：切版本不会因为读到旧 meta.properties 而起不来。
KAFKA_VOL="${KAFKA_VOL:-cmt-bench-kafka-${KAFKA_VER}}"

say() { echo "[$(date +%H:%M:%S)] $*"; }

ensure_net() {
  docker network inspect "$NET" >/dev/null 2>&1 || docker network create "$NET" >/dev/null
  # PG19 是长生命周期容器，切网络时幂等重连
  if docker ps --format '{{.Names}}' | grep -qx car-monit-pg19; then
    docker network connect --alias pg19 "$NET" car-monit-pg19 2>/dev/null || true
  fi
}

running_image() { docker inspect -f '{{.Config.Image}}' "$1" 2>/dev/null; }

start_kafka() {
  if [ "$(running_image cmt-kafka)" = "$KAFKA_IMAGE" ] && docker ps --format '{{.Names}}' | grep -qx cmt-kafka; then
    say "Kafka $KAFKA_VER 已在运行，跳过重建"; return 0
  fi
  docker rm -f cmt-kafka >/dev/null 2>&1 || true
  say "启动 Kafka $KAFKA_VER ($KAFKA_IMAGE)"
  docker run -d --name cmt-kafka --network "$NET" --network-alias kafka --memory 1200m \
    -e KAFKA_NODE_ID=1 \
    -e KAFKA_PROCESS_ROLES=broker,controller \
    -e KAFKA_LISTENERS=INTERNAL://:29092,EXTERNAL://:9092,CONTROLLER://:9093 \
    -e KAFKA_ADVERTISED_LISTENERS=INTERNAL://kafka:29092,EXTERNAL://127.0.0.1:9092 \
    -e KAFKA_LISTENER_SECURITY_PROTOCOL_MAP=INTERNAL:PLAINTEXT,EXTERNAL:PLAINTEXT,CONTROLLER:PLAINTEXT \
    -e KAFKA_CONTROLLER_QUORUM_VOTERS=1@kafka:9093 \
    -e KAFKA_CONTROLLER_LISTENER_NAMES=CONTROLLER \
    -e KAFKA_INTER_BROKER_LISTENER_NAME=INTERNAL \
    -e KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR=1 \
    -e KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR=1 \
    -e KAFKA_TRANSACTION_STATE_LOG_MIN_ISR=1 \
    -e KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS=0 \
    -e KAFKA_AUTO_CREATE_TOPICS_ENABLE=true \
    -e KAFKA_LOG_RETENTION_HOURS=24 \
    -e KAFKA_LOG_SEGMENT_BYTES=536870912 \
    -e KAFKA_HEAP_OPTS="-Xmx768m -Xms384m" \
    -e KAFKA_LOG_DIRS=/var/lib/kafka/data \
    -e KAFKA_NUM_PARTITIONS=4 \
    -p 127.0.0.1:9092:9092 \
    -v "$KAFKA_VOL":/var/lib/kafka/data \
    "$KAFKA_IMAGE" >/dev/null
  for i in $(seq 1 60); do
    docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 --list >/dev/null 2>&1 \
      && { say "Kafka 就绪"; return 0; }
    sleep 2
  done
  say "Kafka 启动失败"; docker logs --tail 40 cmt-kafka; return 1
}

start_redis() {
  if [ "$(running_image cmt-redis)" = "$REDIS_IMAGE" ] && docker ps --format '{{.Names}}' | grep -qx cmt-redis; then
    say "Redis $REDIS_VER 已在运行，跳过重建"; return 0
  fi
  docker rm -f cmt-redis >/dev/null 2>&1 || true
  say "启动 Redis $REDIS_VER ($REDIS_IMAGE)"
  docker run -d --name cmt-redis --network "$NET" --network-alias redis --memory 700m \
    -p 127.0.0.1:6379:6379 "$REDIS_IMAGE" \
    redis-server --appendonly no --maxmemory 512mb --maxmemory-policy allkeys-lru --save "" >/dev/null
  for i in $(seq 1 30); do
    docker exec cmt-redis redis-cli ping 2>/dev/null | grep -q PONG && { say "Redis 就绪"; return 0; }
    sleep 1
  done
  say "Redis 启动失败"; return 1
}

start_flink() {
  if [ "$(running_image cmt-flink-jm)" = "$FLINK_IMAGE" ] && [ "$(running_image cmt-flink-tm)" = "$FLINK_IMAGE" ] \
     && docker ps --format '{{.Names}}' | grep -qx cmt-flink-jm; then
    say "Flink $FLINK_VER 已在运行，跳过重建"; return 0
  fi
  docker rm -f cmt-flink-tm cmt-flink-jm >/dev/null 2>&1 || true
  say "启动 Flink $FLINK_VER ($FLINK_IMAGE)"
  docker run -d --name cmt-flink-jm --network "$NET" --memory 900m \
    -e FLINK_PROPERTIES="jobmanager.rpc.address: cmt-flink-jm
jobmanager.memory.process.size: 640m
jobmanager.memory.jvm-overhead.min: 128m
parallelism.default: 2
rest.port: 8081" \
    -p 127.0.0.1:8081:8081 "$FLINK_IMAGE" jobmanager >/dev/null
  docker run -d --name cmt-flink-tm --network "$NET" --memory 2100m \
    -e FLINK_PROPERTIES="jobmanager.rpc.address: cmt-flink-jm
taskmanager.memory.process.size: 1792m
taskmanager.memory.jvm-metaspace.size: 512m
taskmanager.numberOfTaskSlots: 4
parallelism.default: 2" \
    "$FLINK_IMAGE" taskmanager >/dev/null
  # 必须等到 TM 注册出 slot 再返回：只探 /overview 会在 slots=0 时误判就绪，
  # 随后提交作业拿不到资源，作业进入 RESTARTING 并丢掉 startup=latest 的积压。
  for i in $(seq 1 60); do
    ov=$(curl -s localhost:8081/overview 2>/dev/null)
    slots=$(echo "$ov" | grep -oE '"slots-total":[0-9]+' | cut -d: -f2)
    if [ "${slots:-0}" -ge 4 ]; then
      say "Flink 就绪: $(echo "$ov" | head -c 160)"
      # Kafka 刚重启时 topic leader 选举未完成，等 15s 再让作业订阅
      sleep 15
      return 0
    fi
    sleep 2
  done
  say "Flink 启动失败"; docker logs --tail 40 cmt-flink-jm; return 1
}

case "$ACTION" in
  up)
    ensure_net
    start_kafka || exit 1
    start_redis || exit 1
    start_flink || exit 1
    say "栈已启动: kafka=$KAFKA_VER flink=$FLINK_VER redis=$REDIS_VER"
    ;;
  down)
    docker rm -f cmt-flink-tm cmt-flink-jm cmt-kafka cmt-redis >/dev/null 2>&1 || true
    say "栈已停止（PG19 保留）"
    ;;
  status)
    docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}' | grep -E "cmt-|car-monit-pg19" || true
    ;;
  *) echo "用法: $0 up|down|status [--kafka V] [--flink V] [--redis V]" >&2; exit 2;;
esac

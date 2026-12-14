#!/usr/bin/env bash
# ============================================================================
# 链路 A：MQTT 设备 → 自建 broker → iotda-bridge → Kafka traffic.raw.v1
#
# 与 IoTDA 那条链路的差别只有「数据从哪来」：把 AMQP 输入源换成 MQTT broker。
# 之后的契约映射、Kafka topic、Flink 下游全部不变。
#
# 用法：
#   bash scripts/run-link-a.sh                    # 默认 2 个行程
#   bash scripts/run-link-a.sh --trips=5          # 5 个行程
#   bash scripts/run-link-a.sh --skip-broker      # broker 已在跑，不重复起
#   bash scripts/run-link-a.sh --offline-test     # 额外验证「桥接离线期间消息不丢」
#
# 依赖：
#   - docker（起 broker）
#   - JDK 17+（跑 jar）
#   - Kafka 可达（默认 127.0.0.1:9092）
#   - 两个 jar 已构建：见 §构建
#
# 构建（jar 不入库，需现场构建）：
#   mvn -pl flink-trail-iotda-bridge,flink-trail-simulator -am -DskipTests package
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FLINK_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$FLINK_DIR/.." && pwd)"
EVIDENCE_DIR="${EVIDENCE_DIR:-$REPO_DIR/docs/flink/evidence/$(date +%Y%m%d)-mqtt-link}"

JAR_BRIDGE="${JAR_BRIDGE:-$FLINK_DIR/flink-trail-iotda-bridge/target/flink-trail-iotda-bridge-1.0.0.jar}"
JAR_SIM="${JAR_SIM:-$FLINK_DIR/flink-trail-simulator/target/flink-trail-simulator-1.0.0-shaded.jar}"
JAVA_BIN="${JAVA_BIN:-java}"

MQTT_HOST="${MQTT_HOST:-127.0.0.1}"
MQTT_PORT="${MQTT_PORT:-1883}"
MQTT_USER="${MQTT_USER:-sim}"
MQTT_PASSWORD="${MQTT_PASSWORD:?MQTT_PASSWORD 必须设置（见 deploy/mqtt/.env.example）}"
MQTT_TOPIC_PREFIX="${MQTT_TOPIC_PREFIX:-traffic}"
MQTT_DEVICE_ID="${MQTT_DEVICE_ID:-dev001}"

KAFKA_BOOTSTRAP="${KAFKA_BOOTSTRAP:-127.0.0.1:9092}"
KAFKA_TOPIC="${KAFKA_TOPIC:-traffic.raw.v1}"
KAFKA_DLQ_TOPIC="${KAFKA_DLQ_TOPIC:-traffic-invalid-dlq}"
KAFKA_CONTAINER="${KAFKA_CONTAINER:-kafka4.0}"

MOSQUITTO_CONTAINER="${MOSQUITTO_CONTAINER:-cmt-mosquitto}"
MOSQUITTO_IMAGE="${MOSQUITTO_IMAGE:-docker.1ms.run/library/eclipse-mosquitto:2.0}"

TRIPS=2
INTERVAL_MS=100
SKIP_BROKER=0
OFFLINE_TEST=0

for arg in "$@"; do
  case "$arg" in
    --trips=*)        TRIPS="${arg#*=}" ;;
    --interval-ms=*)  INTERVAL_MS="${arg#*=}" ;;
    --skip-broker)    SKIP_BROKER=1 ;;
    --offline-test)   OFFLINE_TEST=1 ;;
    -h|--help)        sed -n '2,26p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "未知参数: $arg" >&2; exit 2 ;;
  esac
done

log() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }
die() { echo "FATAL: $*" >&2; exit 1; }

# 项目 release=17，WSL 默认 java 是 BiSheng 1.8，按版本号挑而不是假定 PATH 正确
pick_java() {
  local cand="$1" v found
  if command -v "$cand" >/dev/null 2>&1; then
    v=$("$cand" -version 2>&1 | head -1 | sed -n 's/.*version "\([0-9][0-9]*\).*/\1/p')
    if [[ -n "$v" && "$v" -ge 17 ]]; then echo "$cand"; return 0; fi
  fi
  for found in /usr/lib/jvm/java-17*/bin/java /usr/lib/jvm/*-17*/bin/java; do
    [[ -x "$found" ]] && { echo "$found"; return 0; }
  done
  return 1
}
JAVA_BIN=$(pick_java "$JAVA_BIN") \
  || die "找不到 JDK 17+（项目 release=17）。当前 java: $("$JAVA_BIN" -version 2>&1 | head -1)
  安装: sudo dnf install -y java-17-openjdk-headless"

mkdir -p "$EVIDENCE_DIR"

# ---------------------------------------------------------------- 前置检查
log "0. 前置检查"

[[ -f "$JAR_BRIDGE" ]] || die "桥接 jar 不存在: $JAR_BRIDGE
  构建: cd $FLINK_DIR && mvn -pl flink-trail-iotda-bridge -am -DskipTests package"
[[ -f "$JAR_SIM" ]] || die "模拟器 jar 不存在: $JAR_SIM
  构建: cd $FLINK_DIR && mvn -pl flink-trail-simulator -am -DskipTests package"

"$JAVA_BIN" -version 2>&1 | head -1

if command -v docker >/dev/null 2>&1; then
  docker info >/dev/null 2>&1 || die "docker 不可用"
  echo "docker: OK"
fi

kafka_offsets() {
  # 输出「topic:partition:offset」三行；容器名可通过 KAFKA_CONTAINER 覆盖
  docker exec "$KAFKA_CONTAINER" /opt/kafka/bin/kafka-get-offsets.sh \
    --bootstrap-server "$KAFKA_BOOTSTRAP" --topic "$1" 2>/dev/null \
    | awk -F: '{s+=$3} END {print s+0}'
}

# ---------------------------------------------------------------- broker
if [[ "$SKIP_BROKER" == "0" ]]; then
  log "1. 启动 Mosquitto"
  docker rm -f "$MOSQUITTO_CONTAINER" >/dev/null 2>&1 || true
  docker run -d --name "$MOSQUITTO_CONTAINER" --network host --restart unless-stopped \
    -e "MQTT_USER=$MQTT_USER" -e "MQTT_PASSWORD=$MQTT_PASSWORD" \
    -v "$FLINK_DIR/deploy/mqtt/mosquitto.conf:/mosquitto/config/mosquitto.conf:ro" \
    -v "$FLINK_DIR/deploy/mqtt/entrypoint.sh:/entrypoint.sh:ro" \
    -v cmt-mosquitto-data:/mosquitto/data \
    --entrypoint /bin/sh "$MOSQUITTO_IMAGE" /entrypoint.sh >/dev/null
  sleep 3
  docker ps --filter "name=$MOSQUITTO_CONTAINER" --format '{{.Names}} {{.Status}}'
else
  log "1. 跳过 broker 启动（--skip-broker）"
fi

log "1.1 验证鉴权：匿名应被拒、凭据应通过"
if docker exec "$MOSQUITTO_CONTAINER" mosquitto_pub -h 127.0.0.1 -p "$MQTT_PORT" \
     -t healthcheck -m ping >/dev/null 2>&1; then
  die "匿名发布居然成功了 —— allow_anonymous 没生效，验证没有意义"
fi
echo "匿名发布被拒: OK"
docker exec "$MOSQUITTO_CONTAINER" mosquitto_pub -h 127.0.0.1 -p "$MQTT_PORT" \
  -u "$MQTT_USER" -P "$MQTT_PASSWORD" -t healthcheck -m ping -q 1
echo "凭据发布成功: OK"

# ---------------------------------------------------------------- 基线
log "2. 记录 Kafka 基线"
BASE_MAIN=$(kafka_offsets "$KAFKA_TOPIC")
BASE_DLQ=$(kafka_offsets "$KAFKA_DLQ_TOPIC")
echo "$KAFKA_TOPIC=$BASE_MAIN  $KAFKA_DLQ_TOPIC=$BASE_DLQ"

# ---------------------------------------------------------------- 桥接
log "3. 启动桥接（source=mqtt, sink=kafka）"
BRIDGE_LOG="$EVIDENCE_DIR/bridge.log"
: > "$BRIDGE_LOG"
IOTDA_SOURCE=mqtt \
MQTT_HOST="$MQTT_HOST" MQTT_PORT="$MQTT_PORT" \
MQTT_USERNAME="$MQTT_USER" MQTT_PASSWORD="$MQTT_PASSWORD" \
MQTT_TOPIC_PREFIX="$MQTT_TOPIC_PREFIX" MQTT_CLIENT_ID=iotda-bridge \
IOTDA_SINK=kafka KAFKA_BOOTSTRAP="$KAFKA_BOOTSTRAP" \
KAFKA_TOPIC="$KAFKA_TOPIC" KAFKA_DLQ_TOPIC="$KAFKA_DLQ_TOPIC" \
  "$JAVA_BIN" -Dfile.encoding=UTF-8 -jar "$JAR_BRIDGE" \
  > "$EVIDENCE_DIR/bridge.out" 2> "$BRIDGE_LOG" &
BRIDGE_PID=$!
echo "bridge pid=$BRIDGE_PID"

cleanup() {
  if kill -0 "$BRIDGE_PID" 2>/dev/null; then
    kill "$BRIDGE_PID" 2>/dev/null || true
    wait "$BRIDGE_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# 等订阅建立（最多 30 秒）
for i in $(seq 1 30); do
  if grep -q "已连接并订阅" "$BRIDGE_LOG" 2>/dev/null; then break; fi
  sleep 1
done
grep -q "已连接并订阅" "$BRIDGE_LOG" || die "桥接 30 秒内未完成订阅，见 $BRIDGE_LOG"
grep "输入源\|已连接并订阅" "$BRIDGE_LOG"

# ---------------------------------------------------------------- 灌数
log "4. 模拟器上报（--mode=mqtt --trips=$TRIPS）"
"$JAVA_BIN" -jar "$JAR_SIM" --mode=mqtt \
  --broker-host="$MQTT_HOST" --broker-port="$MQTT_PORT" \
  --username="$MQTT_USER" --password="$MQTT_PASSWORD" \
  --topic-prefix="$MQTT_TOPIC_PREFIX" --device-id="$MQTT_DEVICE_ID" \
  --qos=1 --trips="$TRIPS" --interval-ms="$INTERVAL_MS" \
  > "$EVIDENCE_DIR/simulator.log" 2>&1
grep "上报结束" "$EVIDENCE_DIR/simulator.log"

# 等桥接把队列消费完（指标每 30 秒刷新一次）
sleep 35

# ---------------------------------------------------------------- 校验
log "5. 校验"
grep "运行指标" "$BRIDGE_LOG" | tail -2

AFTER_MAIN=$(kafka_offsets "$KAFKA_TOPIC")
AFTER_DLQ=$(kafka_offsets "$KAFKA_DLQ_TOPIC")
DELTA_MAIN=$((AFTER_MAIN - BASE_MAIN))
DELTA_DLQ=$((AFTER_DLQ - BASE_DLQ))
echo "Kafka 增量: $KAFKA_TOPIC=+$DELTA_MAIN  $KAFKA_DLQ_TOPIC=+$DELTA_DLQ"

PUBLISHED=$(grep -o 'published=[0-9]*' "$EVIDENCE_DIR/simulator.log" | tail -1 | cut -d= -f2)
echo "模拟器 published=$PUBLISHED  Kafka 增量=$DELTA_MAIN"

if [[ "$PUBLISHED" != "$DELTA_MAIN" ]]; then
  echo "⚠ 条数不一致：published=$PUBLISHED vs kafka=$DELTA_MAIN"
  RESULT="MISMATCH"
else
  echo "✓ 发 $PUBLISHED 收 $DELTA_MAIN，一一对应"
  RESULT="PASS"
fi

if [[ "$DELTA_DLQ" != "0" ]]; then
  echo "⚠ DLQ 有 $DELTA_DLQ 条，需排查"
  RESULT="DLQ"
fi

# ---------------------------------------------------------------- 离线补投
if [[ "$OFFLINE_TEST" == "1" ]]; then
  log "6. 离线补投验证：停桥接 → 灌数 → 起桥接 → 应全部补回"
  cleanup
  trap - EXIT
  BASE_OFFLINE=$(kafka_offsets "$KAFKA_TOPIC")

  "$JAVA_BIN" -jar "$JAR_SIM" --mode=mqtt \
    --broker-host="$MQTT_HOST" --broker-port="$MQTT_PORT" \
    --username="$MQTT_USER" --password="$MQTT_PASSWORD" \
    --topic-prefix="$MQTT_TOPIC_PREFIX" --device-id="$MQTT_DEVICE_ID" \
    --qos=1 --trips=1 --interval-ms="$INTERVAL_MS" --seed=999 \
    > "$EVIDENCE_DIR/simulator-offline.log" 2>&1
  grep "上报结束" "$EVIDENCE_DIR/simulator-offline.log"

  IOTDA_SOURCE=mqtt \
  MQTT_HOST="$MQTT_HOST" MQTT_PORT="$MQTT_PORT" \
  MQTT_USERNAME="$MQTT_USER" MQTT_PASSWORD="$MQTT_PASSWORD" \
  MQTT_TOPIC_PREFIX="$MQTT_TOPIC_PREFIX" MQTT_CLIENT_ID=iotda-bridge \
  IOTDA_SINK=kafka KAFKA_BOOTSTRAP="$KAFKA_BOOTSTRAP" \
  KAFKA_TOPIC="$KAFKA_TOPIC" KAFKA_DLQ_TOPIC="$KAFKA_DLQ_TOPIC" \
    "$JAVA_BIN" -Dfile.encoding=UTF-8 -jar "$JAR_BRIDGE" \
    > "$EVIDENCE_DIR/bridge-reconnect.out" 2> "$EVIDENCE_DIR/bridge-reconnect.log" &
  BRIDGE_PID=$!
  trap cleanup EXIT

  for i in $(seq 1 30); do
    if grep -q "已连接并订阅" "$EVIDENCE_DIR/bridge-reconnect.log" 2>/dev/null; then break; fi
    sleep 1
  done
  sleep 35
  grep "运行指标" "$EVIDENCE_DIR/bridge-reconnect.log" | tail -1
  AFTER_OFFLINE=$(kafka_offsets "$KAFKA_TOPIC")
  echo "离线补投: Kafka +$((AFTER_OFFLINE - BASE_OFFLINE))"
  if [[ $((AFTER_OFFLINE - BASE_OFFLINE)) -gt 0 ]]; then
    echo "✓ 桥接停机期间的消息在重启后被补投（cleanSession=false + 持久化生效）"
  else
    echo "⚠ 离线期间的消息没有补回，检查 mosquitto 的 persistence 与 max_queued_messages"
    RESULT="OFFLINE_LOST"
  fi
fi

# ---------------------------------------------------------------- 汇总
log "结果"
cat > "$EVIDENCE_DIR/link-a-summary.txt" <<EOF
链路 A：MQTT 设备 → broker → iotda-bridge → Kafka
时间：$(date '+%Y-%m-%d %H:%M:%S %z')
broker：$MQTT_HOST:$MQTT_PORT（$MOSQUITTO_CONTAINER）
device：$MQTT_DEVICE_ID  topic 模板：$MQTT_TOPIC_PREFIX/{deviceId}/{stateType}
模拟器 published=$PUBLISHED
Kafka $KAFKA_TOPIC 增量=$DELTA_MAIN
Kafka $KAFKA_DLQ_TOPIC 增量=$DELTA_DLQ
结论：$RESULT
EOF
cat "$EVIDENCE_DIR/link-a-summary.txt"
echo
echo "证据目录: $EVIDENCE_DIR"

[[ "$RESULT" == "PASS" ]] || exit 1

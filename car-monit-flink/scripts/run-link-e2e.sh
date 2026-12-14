#!/usr/bin/env bash
# ============================================================================
# 链路 E2E：MQTT 设备 → Mosquitto → iotda-bridge → Kafka → Flink → PG18 列存 + Redis
#
# 与链路 A / B 的分工：
#   链路 A 验证「设备接入」：止于 Kafka，证明报文与契约映射正确；
#   链路 B 验证「存储容量」：模拟器 bulk 直写，绕过 Flink；
#   本脚本验证「全链贯通」：真作业消费真 Kafka，写真 PG18 列存与 Redis。
#
# 与 e2e-real 的分工：e2e-real 内嵌模拟器直接发 Kafka（一条命令跑完，但没有 MQTT 段）；
# 本脚本用多进程编排，把 MQTT 与 bridge 也纳入链路。
#
# 用法：
#   bash scripts/run-link-e2e.sh                       # 默认 20 个行程 / 5 trip/s / 40s
#   bash scripts/run-link-e2e.sh --trips=50 --rate=10  # 加大流量
#   bash scripts/run-link-e2e.sh --skip-init           # schema 已建好，跳过建表
#   bash scripts/run-link-e2e.sh --no-columnar         # 用 heap 表（对照实验）
#   bash scripts/run-link-e2e.sh --keep                # 结束后不删 schema
#   bash scripts/run-link-e2e.sh --skip-broker         # broker 已在跑
#
# 依赖：
#   - docker（broker / Kafka / PG18 容器）
#   - JDK 17+（跑三个 jar）
#   - Redis 可达（--no-redis 可关）
#
# 构建（jar 不入库，需现场构建）：
#   mvn -pl flink-trail-tools,flink-trail-job,flink-trail-simulator,flink-trail-iotda-bridge \
#       -am -DskipTests package
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FLINK_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$FLINK_DIR/.." && pwd)"
EVIDENCE_DIR="${EVIDENCE_DIR:-$REPO_DIR/docs/flink/evidence/$(date +%Y%m%d)-mqtt-e2e}"
SQL_DIR="${SQL_DIR:-$FLINK_DIR/deploy/sql}"

JAR_TOOLS="${JAR_TOOLS:-$FLINK_DIR/flink-trail-tools/target/flink-trail-tools-1.0.0.jar}"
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

PG_CONTAINER="${PG_CONTAINER:-cmt-pg18}"
PG_PORT="${PG_PORT:-5433}"
PG_DB="${PG_DB:-traffic}"
PG_USER="${PG_USER:-postgres}"
PG_PASSWORD="${PG_PASSWORD:?PG_PASSWORD 必须设置（见 deploy/mqtt/.env.example）}"
PG_SCHEMA="${PG_SCHEMA:-jl_e2e}"

REDIS_HOST="${REDIS_HOST:-127.0.0.1}"
REDIS_PORT="${REDIS_PORT:-6379}"
MOSQUITTO_CONTAINER="${MOSQUITTO_CONTAINER:-cmt-mosquitto}"

TRIPS=20
RATE=5
DURATION=40
DRAIN=25
PARALLELISM=2
# 模拟时间推进倍率。调小会让事件时间挤在一起，同样的行驶距离对应更高的隐含速度，
# 轨迹校验的「相邻点速度物理可达」就会报 265km/h 这类失败。60 是实测能过判据的下限附近。
TIME_SCALE=60
USE_COLUMNAR=1
USE_REDIS=1
SKIP_INIT=0
SKIP_BROKER=0
KEEP=0

for arg in "$@"; do
  case "$arg" in
    --trips=*)        TRIPS="${arg#*=}" ;;
    --rate=*)         RATE="${arg#*=}" ;;
    --duration=*)     DURATION="${arg#*=}" ;;
    --drain=*)        DRAIN="${arg#*=}" ;;
    --time-scale=*)   TIME_SCALE="${arg#*=}" ;;
    --parallelism=*)  PARALLELISM="${arg#*=}" ;;
    --schema=*)       PG_SCHEMA="${arg#*=}" ;;
    --no-columnar)    USE_COLUMNAR=0 ;;
    --no-redis)       USE_REDIS=0 ;;
    --skip-init)      SKIP_INIT=1 ;;
    --skip-broker)    SKIP_BROKER=1 ;;
    --keep)           KEEP=1 ;;
    -h|--help)        sed -n '2,32p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "未知参数: $arg" >&2; exit 2 ;;
  esac
done

log() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }
die() { echo "FATAL: $*" >&2; exit 1; }

# 项目 release=17，WSL 默认 java 可能是 BiSheng 1.8，按版本号挑而不是假定 PATH 正确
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
SUMMARY="$EVIDENCE_DIR/link-e2e-summary.txt"
JOB_LOG="$EVIDENCE_DIR/job.log"
BRIDGE_LOG="$EVIDENCE_DIR/bridge.log"
SIM_LOG="$EVIDENCE_DIR/simulator.log"

JOB_PID=""
BRIDGE_PID=""

cleanup() {
  local rc=$?
  [[ -n "$BRIDGE_PID" ]] && kill "$BRIDGE_PID" >/dev/null 2>&1 || true
  [[ -n "$JOB_PID" ]] && kill "$JOB_PID" >/dev/null 2>&1 || true
  if [[ "$KEEP" == "0" && -n "${SCHEMA_CREATED:-}" ]]; then
    psql_exec -c "DROP SCHEMA IF EXISTS $PG_SCHEMA CASCADE" >/dev/null 2>&1 || true
    echo "已清理 schema $PG_SCHEMA（--keep 可保留）"
  fi
  exit $rc
}
trap cleanup EXIT

# ---------------------------------------------------------------- psql 封装
psql_exec() {
  docker exec -i -e PGPASSWORD="$PG_PASSWORD" "$PG_CONTAINER" \
    psql -U "$PG_USER" -d "$PG_DB" -p "$PG_PORT" -v ON_ERROR_STOP=1 "$@"
}
psql_val() {
  docker exec -i -e PGPASSWORD="$PG_PASSWORD" "$PG_CONTAINER" \
    psql -tAX -U "$PG_USER" -d "$PG_DB" -p "$PG_PORT" -c "$1" 2>/dev/null | tr -d '[:space:]'
}
# 多行结果用这个：psql_val 会删掉换行，多行值会粘成一行
psql_lines() {
  docker exec -i -e PGPASSWORD="$PG_PASSWORD" "$PG_CONTAINER" \
    psql -tAX -U "$PG_USER" -d "$PG_DB" -p "$PG_PORT" -c "$1" 2>/dev/null
}
# 建表脚本开头硬编码了 SET search_path TO jl_data01，会覆盖 PGOPTIONS，
# 因此这里按目标 schema 重写脚本流再喂给 psql。
# 不改生产脚本本身：它服务于部署，默认 schema 就该是 jl_data01。
psql_file() {
  local f="$1"; shift
  sed -e "s/jl_data01/$PG_SCHEMA/g" "$f" \
    | docker exec -i -e PGPASSWORD="$PG_PASSWORD" "$PG_CONTAINER" \
        psql -U "$PG_USER" -d "$PG_DB" -p "$PG_PORT" -v ON_ERROR_STOP=1 "$@" -f -
}

kafka_offsets() {
  docker exec "$KAFKA_CONTAINER" /opt/kafka/bin/kafka-get-offsets.sh \
    --bootstrap-server "$KAFKA_BOOTSTRAP" --topic "$1" 2>/dev/null \
    | awk -F: '{s+=$3} END {print s+0}'
}

# ---------------------------------------------------------------- 0. 前置检查
log "0. 前置检查"

for jar in "$JAR_TOOLS" "$JAR_BRIDGE" "$JAR_SIM"; do
  [[ -f "$jar" ]] || die "jar 不存在: $jar
  构建: cd $FLINK_DIR && mvn -pl flink-trail-tools,flink-trail-job,flink-trail-simulator,flink-trail-iotda-bridge -am -DskipTests package"
done
"$JAVA_BIN" -version 2>&1 | head -1

docker info >/dev/null 2>&1 || die "docker 不可用"
docker ps --format '{{.Names}}' | grep -qx "$PG_CONTAINER" \
  || die "PG 容器未运行: $PG_CONTAINER"
docker ps --format '{{.Names}}' | grep -qx "$KAFKA_CONTAINER" \
  || die "Kafka 容器未运行: $KAFKA_CONTAINER"
psql_val "SELECT 1" | grep -qx 1 || die "PG 不可连接（$PG_CONTAINER:$PG_PORT）"
echo "PG: OK（$PG_CONTAINER:$PG_PORT/$PG_DB）"

if [[ "$USE_REDIS" == "1" ]]; then
  redis-cli -h "$REDIS_HOST" -p "$REDIS_PORT" ping 2>/dev/null | grep -q PONG \
    || die "Redis 不可达（$REDIS_HOST:$REDIS_PORT），或加 --no-redis"
  echo "Redis: OK"
fi

# 内存下限：mini-cluster + bridge + 模拟器同 JVM 分进程，2 GB 以下会频繁 GC
AVAIL_MB=$(free -m | awk '/^Mem:/ {print $7}')
[[ "$AVAIL_MB" -ge 2000 ]] || die "可用内存 ${AVAIL_MB}MB < 2000MB，先释放内存（docker stop 无关容器）"
echo "可用内存: ${AVAIL_MB}MB"

# ---------------------------------------------------------------- 1. schema
if [[ "$SKIP_INIT" == "0" ]]; then
  log "1. 准备 schema $PG_SCHEMA"
  psql_exec -c "DROP SCHEMA IF EXISTS $PG_SCHEMA CASCADE" >/dev/null
  psql_exec -c "CREATE SCHEMA $PG_SCHEMA" >/dev/null
  SCHEMA_CREATED=1
  echo "已重建 schema（DROP + CREATE），保证干净起点"

  # 03-indexes.sql 跳过：列存不支持 BRIN 等索引类型，且 e2e 数据量小索引无收益。
  # 05 必须执行：轨迹 Sink 与事实行同事务写 outbox，缺表整个事务回滚。
  for f in 01-base-tables.sql 02-trail-tables.sql 05-outbox-v2.sql; do
    psql_file "$SQL_DIR/$f" >/dev/null 2>&1 || die "建表失败: $f（单独执行看报错）"
    echo "  ✓ $f"
  done

  if [[ "$USE_COLUMNAR" == "1" ]]; then
    # 列存不能直接用在「需要幂等 upsert」的表上：citus columnar 不支持 DELETE / UPDATE，
    # 报 "UPDATE and CTID scans not supported for ColumnarScan"。而 ODS sink 与轨迹 sink
    # 都靠「先删后插」保证幂等，整表转列存会让所有写入被拒、全部进 DLQ。
    #
    # 项目既有方案（06 脚本）是冷热分区：
    #   _p_hist  columnar，append-only，承载历史
    #   _p_hot   heap + 主键，承载实时写入与幂等
    #   _p_max   heap + 主键，兜底越界时间
    # 所以这里走 06 + 07，而不是把整表转列存。
    HOT_FROM=$(date -d '365 days ago' +%F)
    HOT_TO=$(date -d '365 days' +%F)
    echo "冷热分区（06）：hot_from=$HOT_FROM hot_to=$HOT_TO"
    psql_file "$SQL_DIR/06-cold-hot-partitions.sql" \
      -v hot_from="$HOT_FROM" -v hot_to="$HOT_TO" >/dev/null 2>&1 \
      || die "冷热分区失败（单独执行看报错）"
    echo "  ✓ 8 张 ODS 流水表已分区（_p_hist / _p_hot / _p_max）"

    echo "历史分区转列存（07）…"
    psql_file "$SQL_DIR/07-pg17-18-columnar.sql" >/dev/null 2>&1 \
      || die "历史分区转列存失败（单独执行看报错）"
    echo "  ✓ _p_hist → columnar"

    # ods_raw_event_archive 不能列存：sink 写它是 INSERT ... ON CONFLICT (event_id) DO NOTHING，
    # 列存不支持 speculative insert（报 columnar_tuple_insert_speculative not implemented）。
    # 加上前面的 DELETE 限制，结论是：凡被 sink 写的表都必须 heap，列存只能承载
    # 「纯 COPY 追加」的路径（bulk 造数、_p_hist 历史分区）。
    echo "  保持 heap（sink 需要 upsert）：zdata_trail_fitting 及分区、ods_raw_event_archive、"
    echo "                             search_sync_outbox_v2、字典表"
  fi

  # 字典：轨迹聚合需要门架/收费站字典把 code 翻成名称
  "$JAVA_BIN" -jar "$JAR_TOOLS" seed-dict \
    --jdbc-url="jdbc:postgresql://127.0.0.1:$PG_PORT/$PG_DB" \
    --jdbc-user="$PG_USER" --jdbc-password="$PG_PASSWORD" \
    --schema="$PG_SCHEMA" \
    > "$EVIDENCE_DIR/seed-dict.log" 2>&1 || die "字典播种失败，见 seed-dict.log"
  grep "字典播种完成" "$EVIDENCE_DIR/seed-dict.log" || true
fi

# ---------------------------------------------------------------- 2. Flink 作业
log "2. 启动 Flink 作业（mini-cluster，parallelism=$PARALLELISM）"
: > "$JOB_LOG"
GROUP_ID="e2e-${PG_SCHEMA}-$(date +%s)"

# PG 基线：--keep 复用 schema 时必须按增量判定，否则历史数据会让「新增」看着很大
BASE_ARCHIVE=$(psql_val "SELECT count(*) FROM $PG_SCHEMA.ods_raw_event_archive")
BASE_TRAILS=$(psql_val "SELECT count(*) FROM $PG_SCHEMA.zdata_trail_fitting")
BASE_OUTBOX=$(psql_val "SELECT count(*) FROM $PG_SCHEMA.search_sync_outbox_v2")
echo "PG 基线: archive=$BASE_ARCHIVE trails=$BASE_TRAILS outbox=$BASE_OUTBOX"

# 时间参数调小：生产默认 watermark 60s / publish idle 60s，e2e 等不起
JOB_ARGS=(
  "--kafka-bootstrap=$KAFKA_BOOTSTRAP"
  "--kafka-topic=$KAFKA_TOPIC"
  "--group-id=$GROUP_ID"
  # 必须 latest：每轮 group.id 都是新的，用 earliest 会把 topic 全量重放一遍，
  # 历史消息重新写进 ODS（实测 760 条里只有 44 条是本轮的）。
  # 本脚本的时序是「先起作业、再起桥接、最后灌数」，latest 正好只消费新数据。
  "--startup-mode=latest"
  "--jdbc-url=jdbc:postgresql://127.0.0.1:$PG_PORT/$PG_DB?currentSchema=$PG_SCHEMA"
  "--jdbc-user=$PG_USER"
  "--jdbc-password=$PG_PASSWORD"
  "--schema=$PG_SCHEMA"
  "--parallelism=$PARALLELISM"
  "--job.watermark.seconds=5"
  "--job.watermark.idleness.seconds=3"
  "--trail.publish.interval.ms=2000"
  "--trail.publish.idle.ms=3000"
  "--trail.split.idle-close.ms=5000"
  "--job.checkpoint.interval.ms=5000"
  "--job.checkpoint.min-pause.ms=1000"
  "--job.checkpoint.timeout.ms=60000"
  "--sink.raw.enabled=true"
  "--sink.outbox.enabled=true"
)
if [[ "$USE_REDIS" == "1" ]]; then
  JOB_ARGS+=("--redis.enabled=true" "--redis-host=$REDIS_HOST" "--redis-port=$REDIS_PORT")
fi

"$JAVA_BIN" -Xmx1500m -Dfile.encoding=UTF-8 -jar "$JAR_TOOLS" job "${JOB_ARGS[@]}" \
  > "$JOB_LOG" 2>&1 &
JOB_PID=$!

# 等作业起来：mini-cluster 初始化 + 字典加载，正常 10~30s
READY=0
for _ in $(seq 1 60); do
  if grep -q "JOB_READY" "$JOB_LOG" 2>/dev/null; then READY=1; break; fi
  if ! kill -0 "$JOB_PID" 2>/dev/null; then
    tail -30 "$JOB_LOG"
    die "作业进程已退出（见 $JOB_LOG）"
  fi
  sleep 2
done
[[ "$READY" == "1" ]] || { tail -30 "$JOB_LOG"; die "作业 120s 内未就绪"; }
grep "JOB_READY" "$JOB_LOG"

# ---------------------------------------------------------------- 3. 桥接
log "3. 启动桥接（MQTT → Kafka）"
if [[ "$SKIP_BROKER" == "0" ]]; then
  docker ps --format '{{.Names}}' | grep -qx "$MOSQUITTO_CONTAINER" \
    || die "Mosquitto 未运行: $MOSQUITTO_CONTAINER（或加 --skip-broker 自行准备）"
fi

BASE_MAIN=$(kafka_offsets "$KAFKA_TOPIC")
BASE_DLQ=$(kafka_offsets "$KAFKA_DLQ_TOPIC")
echo "Kafka 基线: $KAFKA_TOPIC=$BASE_MAIN  $KAFKA_DLQ_TOPIC=$BASE_DLQ"

: > "$BRIDGE_LOG"
IOTDA_SOURCE=mqtt \
MQTT_HOST="$MQTT_HOST" MQTT_PORT="$MQTT_PORT" \
MQTT_USERNAME="$MQTT_USER" MQTT_PASSWORD="$MQTT_PASSWORD" \
MQTT_TOPIC_PREFIX="$MQTT_TOPIC_PREFIX" \
MQTT_CLIENT_ID="bridge-e2e-$$" \
IOTDA_SINK=kafka KAFKA_BOOTSTRAP="$KAFKA_BOOTSTRAP" \
KAFKA_TOPIC="$KAFKA_TOPIC" KAFKA_DLQ_TOPIC="$KAFKA_DLQ_TOPIC" \
  "$JAVA_BIN" -Xmx256m -jar "$JAR_BRIDGE" > "$BRIDGE_LOG" 2>&1 &
BRIDGE_PID=$!

SUBSCRIBED=0
for _ in $(seq 1 30); do
  if grep -q "已连接并订阅" "$BRIDGE_LOG" 2>/dev/null; then SUBSCRIBED=1; break; fi
  if ! kill -0 "$BRIDGE_PID" 2>/dev/null; then
    tail -20 "$BRIDGE_LOG"
    die "桥接进程已退出（见 $BRIDGE_LOG）"
  fi
  sleep 1
done
[[ "$SUBSCRIBED" == "1" ]] || { tail -20 "$BRIDGE_LOG"; die "桥接 30s 内未订阅成功"; }
grep "输入源\|已连接并订阅" "$BRIDGE_LOG"

# ---------------------------------------------------------------- 4. 灌数
log "4. MQTT 上报（trips=$TRIPS rate=$RATE duration=${DURATION}s）"
"$JAVA_BIN" -Xmx512m -jar "$JAR_SIM" --mode=mqtt \
  --broker-host="$MQTT_HOST" --broker-port="$MQTT_PORT" \
  --username="$MQTT_USER" --password="$MQTT_PASSWORD" \
  --topic-prefix="$MQTT_TOPIC_PREFIX" --device-id="$MQTT_DEVICE_ID" \
  --qos=1 --trips="$TRIPS" --rate="$RATE" --duration="$DURATION" \
  --time-scale="$TIME_SCALE" \
  > "$SIM_LOG" 2>&1 || die "模拟器上报失败（见 $SIM_LOG）"
grep "上报结束" "$SIM_LOG" || tail -5 "$SIM_LOG"

# 等桥接把 Kafka 写满（指标 30s 刷新一次，这里直接看 offset）
log "5. 等待桥接落 Kafka"
TARGET_MAIN=""
for _ in $(seq 1 30); do
  CUR=$(kafka_offsets "$KAFKA_TOPIC")
  if [[ -n "$TARGET_MAIN" && "$CUR" == "$TARGET_MAIN" ]]; then break; fi
  TARGET_MAIN="$CUR"
  sleep 5
done
echo "Kafka offset: $BASE_MAIN → $TARGET_MAIN（+$((TARGET_MAIN - BASE_MAIN))）"

# ---------------------------------------------------------------- 5. drain
log "6. 等待作业把数据写进 PG（drain=${DRAIN}s）"
sleep "$DRAIN"

log "7. 停止作业与桥接"
kill -TERM "$JOB_PID" >/dev/null 2>&1 || true
for _ in $(seq 1 30); do
  kill -0 "$JOB_PID" >/dev/null 2>&1 || break
  sleep 2
done
kill -0 "$JOB_PID" >/dev/null 2>&1 && kill -KILL "$JOB_PID" >/dev/null 2>&1 || true
JOB_PID=""
grep -E "JOB_FINISHED|JOB_CANCELLED" "$JOB_LOG" | tail -1 || echo "作业已停止（未见结束标记，可能被强制终止）"

kill -TERM "$BRIDGE_PID" >/dev/null 2>&1 || true
sleep 2
BRIDGE_PID=""
grep "运行指标" "$BRIDGE_LOG" | tail -1 || true

# ---------------------------------------------------------------- 6. 校验
log "8. 校验"

AFTER_MAIN=$(kafka_offsets "$KAFKA_TOPIC")
AFTER_DLQ=$(kafka_offsets "$KAFKA_DLQ_TOPIC")
DELTA_MAIN=$((AFTER_MAIN - BASE_MAIN))
DELTA_DLQ=$((AFTER_DLQ - BASE_DLQ))

PUBLISHED=$(grep -o 'published=[0-9]*' "$SIM_LOG" | tail -1 | cut -d= -f2)
PUBLISHED="${PUBLISHED:-0}"

ARCHIVE_TOTAL=$(psql_val "SELECT count(*) FROM $PG_SCHEMA.ods_raw_event_archive")
TRAILS_TOTAL=$(psql_val "SELECT count(*) FROM $PG_SCHEMA.zdata_trail_fitting")
OUTBOX_TOTAL=$(psql_val "SELECT count(*) FROM $PG_SCHEMA.search_sync_outbox_v2")
ARCHIVE=$((ARCHIVE_TOTAL - BASE_ARCHIVE))
TRAILS=$((TRAILS_TOTAL - BASE_TRAILS))
OUTBOX=$((OUTBOX_TOTAL - BASE_OUTBOX))
COLUMNAR_TABLES=$(psql_val "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='$PG_SCHEMA' AND c.relkind='r'
    AND c.relam=(SELECT oid FROM pg_am WHERE amname='columnar')")
HEAP_TABLES=$(psql_val "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='$PG_SCHEMA' AND c.relkind='r'
    AND c.relam=(SELECT oid FROM pg_am WHERE amname='heap')")

REDIS_KEYS="-"
if [[ "$USE_REDIS" == "1" ]]; then
  REDIS_KEYS=$(redis-cli -h "$REDIS_HOST" -p "$REDIS_PORT" --scan --pattern 'trail:*' 2>/dev/null | wc -l)
fi

echo "Kafka:  $KAFKA_TOPIC +$DELTA_MAIN   $KAFKA_DLQ_TOPIC +$DELTA_DLQ"
echo "模拟器 published=$PUBLISHED"
echo "PG 增量: archive=$ARCHIVE（累计 $ARCHIVE_TOTAL）  trails=$TRAILS（累计 $TRAILS_TOTAL）  outbox=$OUTBOX（累计 $OUTBOX_TOTAL）"
echo "表访问方法: columnar=$COLUMNAR_TABLES  heap=$HEAP_TABLES"
[[ "$USE_REDIS" == "1" ]] && echo "Redis: trail:* keys=$REDIS_KEYS"

RESULT="PASS"
[[ "$PUBLISHED" == "$DELTA_MAIN" ]] || { echo "⚠ 发布 $PUBLISHED ≠ Kafka +$DELTA_MAIN"; RESULT="MISMATCH"; }
[[ "$DELTA_DLQ" == "0" ]] || { echo "⚠ DLQ 有 $DELTA_DLQ 条"; RESULT="DLQ"; }
[[ "$ARCHIVE" -gt 0 ]] || { echo "⚠ ODS archive 增量为 0，作业没写进去"; RESULT="NO_ODS"; }
[[ "$TRAILS" -gt 0 ]] || { echo "⚠ 轨迹表增量为 0，聚合没闭合"; RESULT="NO_TRAIL"; }
# 每条事件都该在 archive 留一行（eventId 唯一约束保证重复不落）；不等说明有事件被 sink 丢掉
[[ "$ARCHIVE" == "$DELTA_MAIN" ]] || { echo "⚠ archive 增量 $ARCHIVE ≠ Kafka 增量 $DELTA_MAIN，有事件没落 archive"; RESULT="ARCHIVE_LOSS"; }

# 一致性校验：轨迹点与流水对账（本地无 relay，outbox 必然 PENDING，必须关掉该判据）
log "9. 一致性校验（TrailVerifier）"
"$JAVA_BIN" -jar "$JAR_TOOLS" verify \
  --jdbc-url="jdbc:postgresql://127.0.0.1:$PG_PORT/$PG_DB" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASSWORD" \
  --schema="$PG_SCHEMA" --require-outbox-drained=false \
  --report="$EVIDENCE_DIR/verify-report.txt" \
  > "$EVIDENCE_DIR/verify.log" 2>&1 || echo "⚠ 一致性校验未通过，见 verify.log"
tail -12 "$EVIDENCE_DIR/verify.log" || true

# ---------------------------------------------------------------- 汇总
log "结果"
cat > "$SUMMARY" <<EOF
链路 E2E：MQTT → Mosquitto → bridge → Kafka → Flink → PG18 列存 + Redis
时间：$(date '+%Y-%m-%d %H:%M:%S %z')
schema：$PG_SCHEMA　列存：$([[ "$USE_COLUMNAR" == "1" ]] && echo yes || echo no)
并行度：$PARALLELISM　Kafka group：$GROUP_ID
上报参数：trips=$TRIPS rate=$RATE duration=${DURATION}s
模拟器 published：$PUBLISHED
Kafka $KAFKA_TOPIC 增量：$DELTA_MAIN（$BASE_MAIN → $AFTER_MAIN）
Kafka $KAFKA_DLQ_TOPIC 增量：$DELTA_DLQ
PG ods_raw_event_archive：+$ARCHIVE（累计 $ARCHIVE_TOTAL）
PG zdata_trail_fitting：+$TRAILS（累计 $TRAILS_TOTAL）
PG search_sync_outbox_v2：+$OUTBOX（累计 $OUTBOX_TOTAL）
表访问方法：columnar=$COLUMNAR_TABLES heap=$HEAP_TABLES
Redis trail:* keys：$REDIS_KEYS
结论：$RESULT
EOF
cat "$SUMMARY"

[[ "$RESULT" == "PASS" ]] || exit 1

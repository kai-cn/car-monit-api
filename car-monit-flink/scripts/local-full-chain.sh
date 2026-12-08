#!/usr/bin/env bash
# ============================================================================
# 无 Docker 的本地全链路编排（Kafka -> Flink -> PostgreSQL -> Redis -> 校验）。
#
# 本脚本是 e2e-2e8.sh 的「裸机」版本：适用于只有 2 vCPU / 4 GiB、没有 Docker
# 的沙箱，按阶段启动/停止组件，避免 Flink 与 ES/API 同时常驻触发 OOM。
#
# 用法：
#   ./scripts/local-full-chain.sh --stage=all --duration=180 --rate=10
#   ./scripts/local-full-chain.sh --stage=core         # 只起 PG/Redis/Kafka
#   ./scripts/local-full-chain.sh --stage=job          # 起 Flink + 提交作业
#   ./scripts/local-full-chain.sh --stage=produce --duration=120 --rate=20
#   ./scripts/local-full-chain.sh --stage=verify
#   ./scripts/local-full-chain.sh --stage=stop
#
# 依赖：
#   /workspace/rt/kafka、/workspace/rt/flink、/usr/lib/jvm/java-11-openjdk-amd64
#   可用 RT_HOME / KAFKA_HOME / FLINK_HOME / JAVA_BIN 覆盖。
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RT_HOME="${RT_HOME:-/workspace/rt}"
KAFKA_HOME="${KAFKA_HOME:-${RT_HOME}/kafka}"
FLINK_HOME="${FLINK_HOME:-${RT_HOME}/flink}"
JAVA="${JAVA_BIN:-/usr/lib/jvm/java-11-openjdk-amd64/bin/java}"
# Flink / Kafka 的启动脚本读 JAVA_HOME；登录 shell 可能是 JDK 25，必须显式覆盖。
export JAVA_HOME="${CHAIN_JAVA_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
TOOLS_JAR="${ROOT}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
JOB_JAR="${ROOT}/flink-trail-job/target/flink-trail-job-1.0.0.jar"
SIM_JAR="${ROOT}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"

PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-gaussdb}"
PGPASSWORD="${PGPASSWORD:-gaussdb}"
PGDATABASE="${PGDATABASE:-ruoyi}"
PGSCHEMA="${PGSCHEMA:-jl_data01}"
JDBC_URL="jdbc:postgresql://${PGHOST}:${PGPORT}/${PGDATABASE}?currentSchema=${PGSCHEMA}"
export PGPASSWORD

STAGE=all
DURATION=180
RATE=10
PARALLELISM=2
FRESH_TOPICS=true
STAMP="$(date +%Y%m%d-%H%M%S)"
EVIDENCE="${ROOT}/../docs/flink/evidence/${STAMP}-local-chain"
TOPIC=device-raw-data
DLQ=trail-invalid-dlq
LATE=trail-late-events

for arg in "$@"; do
  case "$arg" in
    --stage=*) STAGE="${arg#*=}" ;;
    --duration=*) DURATION="${arg#*=}" ;;
    --rate=*) RATE="${arg#*=}" ;;
    --parallelism=*) PARALLELISM="${arg#*=}" ;;
    --no-fresh-topics) FRESH_TOPICS=false ;;
    --out=*) EVIDENCE="${arg#*=}" ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done
mkdir -p "${EVIDENCE}"
LOG() { echo "[$(date '+%H:%M:%S')] $*" | tee -a "${EVIDENCE}/run.log"; }
PSQL=(psql -h "${PGHOST}" -p "${PGPORT}" -U "${PGUSER}" -d "${PGDATABASE}" -v ON_ERROR_STOP=1 -q)
KAFKA_BIN="${KAFKA_HOME}/bin"

wait_port() {
  local host="$1" port="$2" tries="${3:-60}"
  for i in $(seq 1 "${tries}"); do
    (echo > "/dev/tcp/${host}/${port}") >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

start_pg() {
  pg_ctlcluster 16 main start 2>/dev/null || true
  for i in $(seq 1 30); do
    pg_isready -h "${PGHOST}" -p "${PGPORT}" -U "${PGUSER}" >/dev/null 2>&1 && break
    sleep 1
  done
  LOG "PostgreSQL 就绪: $( "${PSQL[@]}" -tAc 'select version()' 2>/dev/null | cut -c1-30 )"
}

start_redis() {
  if redis-cli -h 127.0.0.1 ping >/dev/null 2>&1; then
    LOG "Redis 已在运行"
    return
  fi
  redis-server --daemonize yes --maxmemory 128mb --maxmemory-policy allkeys-lru --save '' \
    --appendonly no --port 6379 >/dev/null 2>&1
  wait_port 127.0.0.1 6379 20 && LOG "Redis 已启动"
}

start_kafka() {
  if wait_port 127.0.0.1 9092 2; then
    LOG "Kafka 已在运行"
    return
  fi
  ( cd "${KAFKA_HOME}" && KAFKA_HEAP_OPTS="-Xms192m -Xmx384m -XX:ActiveProcessorCount=2" \
      setsid nohup bin/kafka-server-start.sh config/kraft/server.properties \
      > "${EVIDENCE}/kafka.log" 2>&1 < /dev/null & )
  wait_port 127.0.0.1 9092 60 && LOG "Kafka 已启动" || { LOG "Kafka 启动失败"; return 1; }
}

ensure_topics() {
  local topics
  topics=$("${KAFKA_BIN}/kafka-topics.sh" --bootstrap-server 127.0.0.1:9092 --list 2>/dev/null)
  for t in "${TOPIC}" "${DLQ}" "${LATE}"; do
    if [[ "${FRESH_TOPICS}" == "true" ]] || ! grep -qx "${t}" <<< "${topics}"; then
      "${KAFKA_BIN}/kafka-topics.sh" --bootstrap-server 127.0.0.1:9092 --delete --topic "${t}" >/dev/null 2>&1 || true
    fi
  done
  # 删除是异步的：轮询直到消失，避免 create 撞旧 topic（历史 BUG-16）
  for i in $(seq 1 40); do
    topics=$("${KAFKA_BIN}/kafka-topics.sh" --bootstrap-server 127.0.0.1:9092 --list 2>/dev/null)
    left=0
    for t in "${TOPIC}" "${DLQ}" "${LATE}"; do
      grep -qx "${t}" <<< "${topics}" && left=1
    done
    [[ "${left}" == "0" ]] && break
    sleep 2
  done
  "${KAFKA_BIN}/kafka-topics.sh" --bootstrap-server 127.0.0.1:9092 \
    --create --topic "${TOPIC}" --partitions 6 --replication-factor 1 >/dev/null 2>&1 || true
  "${KAFKA_BIN}/kafka-topics.sh" --bootstrap-server 127.0.0.1:9092 \
    --create --topic "${DLQ}" --partitions 3 --replication-factor 1 >/dev/null 2>&1 || true
  "${KAFKA_BIN}/kafka-topics.sh" --bootstrap-server 127.0.0.1:9092 \
    --create --topic "${LATE}" --partitions 3 --replication-factor 1 >/dev/null 2>&1 || true
  "${KAFKA_BIN}/kafka-topics.sh" --bootstrap-server 127.0.0.1:9092 --describe --topic "${TOPIC}" \
    | tee "${EVIDENCE}/topics.txt" | head -3
}

init_db() {
  for f in 01-base-tables.sql 02-trail-tables.sql 03-indexes.sql 05-outbox-v2.sql; do
    LOG "初始化 ${f}"
    "${PSQL[@]}" -f "${ROOT}/deploy/sql/${f}" >/dev/null 2>>"${EVIDENCE}/init-db.log" || return 1
  done
}

seed_dictionary() {
  LOG "播种字典（路网 -> ods_szdn_*）"
  "${JAVA}" -Xms128m -Xmx384m -jar "${SIM_JAR}" --mode=seed-dictionary \
    --jdbc-url="${JDBC_URL}" --jdbc-user="${PGUSER}" --jdbc-password="${PGPASSWORD}" \
    >> "${EVIDENCE}/seed-dictionary.log" 2>&1
}

start_flink() {
  if curl -sf http://127.0.0.1:8081/overview >/dev/null 2>&1; then
    LOG "Flink 已在运行"
    return
  fi
  # 2 vCPU 沙箱在 PG COPY 高负载时会出现秒级 GC/调度抖动，默认 10s 心跳窗口
  # 会让 JM/TM 互相判死（实测两侧同时 TimeoutException）；放宽到 60s。
  if [[ -f "${FLINK_HOME}/conf/flink-conf.yaml" ]] \
      && ! grep -q '^heartbeat.timeout:' "${FLINK_HOME}/conf/flink-conf.yaml"; then
    printf '\nheartbeat.timeout: 60000\n' >> "${FLINK_HOME}/conf/flink-conf.yaml"
  fi
  setsid nohup "${FLINK_HOME}/bin/start-cluster.sh" >> "${EVIDENCE}/flink-start.log" 2>&1 < /dev/null &
  for i in $(seq 1 60); do
    curl -sf http://127.0.0.1:8081/overview >/dev/null 2>&1 && { LOG "Flink 就绪"; return 0; }
    sleep 1
  done
  LOG "Flink 启动失败"; return 1
}

cancel_jobs() {
  "${FLINK_HOME}/bin/flink" list 2>/dev/null | awk '/RUNNING|RESTARTING/ {print $4}' | while read -r jid; do
    [[ -n "${jid}" ]] && "${FLINK_HOME}/bin/flink" cancel "${jid}" >/dev/null 2>&1 || true
  done
}

submit_job() {
  cancel_jobs
  local out
  out=$("${FLINK_HOME}/bin/flink" run -d -c com.ruoyi.flink.job.TrailPipelineJob "${JOB_JAR}" \
    --kafka.bootstrap.servers 127.0.0.1:9092 \
    --kafka.topic.raw "${TOPIC}" \
    --kafka.topic.dlq "${DLQ}" \
    --kafka.topic.late "${LATE}" \
    --kafka.group.id "flink-trail-job-local-${STAMP}" \
    --job.parallelism "${PARALLELISM}" \
    --job.checkpoint.dir "file:///workspace/rt/flink-checkpoints/${STAMP}" \
    --job.checkpoint.interval.ms 30000 \
    --jdbc.url "${JDBC_URL}" \
    --jdbc.username "${PGUSER}" \
    --jdbc.password "${PGPASSWORD}" \
    --jdbc.schema "${PGSCHEMA}" \
    --dictionary.db.enabled true \
    --sink.raw.enabled true \
    --sink.outbox.enabled true \
    --redis.enabled true \
    --redis.host 127.0.0.1 --redis.port 6379 2>&1)
  echo "${out}" | tee "${EVIDENCE}/submit.txt"
  local jid
  jid=$(echo "${out}" | grep -oE '[0-9a-f]{32}' | head -1)
  echo "flink-trail-job-local-${STAMP}" > "${EVIDENCE}/job-group.txt"
  [[ -n "${jid}" ]] && echo "${jid}" > "${EVIDENCE}/job-id.txt"
  LOG "作业已提交: ${jid:-unknown}"
}

produce() {
  LOG "模拟生产：rate=${RATE} trips/s duration=${DURATION}s"
  "${JAVA}" -Xms128m -Xmx512m -XX:ActiveProcessorCount=2 -jar "${SIM_JAR}" --mode=produce \
    --bootstrap 127.0.0.1:9092 --topic "${TOPIC}" \
    --rate "${RATE}" --duration "${DURATION}" --time-scale 30 \
    --dup-rate 0.02 --late-rate 0.05 --late-seconds 90 \
    > "${EVIDENCE}/producer.log" 2>&1
  LOG "生产结束: $(grep -E '发送|sent|完成' "${EVIDENCE}/producer.log" | tail -1)"
}

verify() {
  LOG "一致性校验（最近 30 分钟）"
  "${JAVA}" -Xms128m -Xmx600m -cp "${TOOLS_JAR}" com.ruoyi.flink.tools.ToolCli verify \
    --jdbc-url="${JDBC_URL}" --jdbc-user="${PGUSER}" --jdbc-password="${PGPASSWORD}" \
    --schema="${PGSCHEMA}" --recent-minutes=30 --require-outbox-drained=false \
    --report="${EVIDENCE}/verify-report.txt" >> "${EVIDENCE}/verify.log" 2>&1
  local rc=$?
  "${PSQL[@]}" -At -F'|' -c "
    SELECT 'trail_window', count(*) FROM ${PGSCHEMA}.zdata_trail_fitting WHERE extime >= now() - interval '30 minutes'
    UNION ALL SELECT 'archive', count(*) FROM ${PGSCHEMA}.ods_raw_event_archive
    UNION ALL SELECT 'outbox_pending', count(*) FROM ${PGSCHEMA}.search_sync_outbox_v2 WHERE status='PENDING';" \
    | tee "${EVIDENCE}/db-summary.txt"
  "${KAFKA_BIN}/kafka-consumer-groups.sh" --bootstrap-server 127.0.0.1:9092 \
    --describe --group "$(cat "${EVIDENCE}/job-group.txt" 2>/dev/null || echo flink-trail-job-v2)" \
    > "${EVIDENCE}/consumer-groups.txt" 2>&1 || true
  # 原实现把 redis-cli 写在同一行 `|| true` 之后，被 shell 当成 true 的参数，
  # 导致 redis-dbsize.txt 永远为空；这里独立成行。
  redis-cli dbsize | tee "${EVIDENCE}/redis-dbsize.txt"
  LOG "校验退出码=${rc}，报告 ${EVIDENCE}/verify-report.txt"
  return ${rc}
}

stop_all() {
  "${FLINK_HOME}/bin/stop-cluster.sh" >/dev/null 2>&1 || true
  "${KAFKA_BIN}/kafka-server-stop.sh" >/dev/null 2>&1 || true
  echo "已停止 Flink / Kafka；PostgreSQL/Redis 保留（数据在库）"
}

case "${STAGE}" in
  core) start_pg; start_redis; start_kafka; ensure_topics ;;
  database) start_pg; init_db ;;
  dict) seed_dictionary ;;
  flink) start_flink ;;
  job) start_pg; start_kafka; start_flink; ensure_topics; submit_job ;;
  produce) produce ;;
  verify) verify ;;
  all)
    start_pg; start_redis; start_kafka; ensure_topics
    init_db; seed_dictionary
    start_flink; submit_job
    sleep 5
    produce
    sleep 35
    verify
    ;;
  stop) stop_all ;;
  *) echo "未知 stage: ${STAGE}"; exit 2 ;;
esac

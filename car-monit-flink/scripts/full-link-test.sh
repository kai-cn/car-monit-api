#!/usr/bin/env bash
# ============================================================================
# 真实中间件全链路测试：Kafka(KRaft) + PostgreSQL + Redis + Flink 1.17 集群
#
# 与 `run-local-e2e.sh` 的区别：
#   - 不使用内嵌 Kafka/PG，全部是独立进程/容器；
#   - Flink 作业提交到真实 JobManager/TaskManager（不是 mini-cluster）；
#   - 校验作业在真实网络、真实 checkpoint、真实 JDBC 连接池下的行为。
#
# 用法：
#   ./scripts/full-link-test.sh                      # 默认 90s / 40 trips/s
#   ./scripts/full-link-test.sh --duration=300 --rate=200 --parallelism=4
#   ./scripts/full-link-test.sh --fresh=false --keep=true   # 复用数据/保留容器
#
# 退出码：0 = 全链路 PASS；非 0 = 失败（日志保留在 target/full-link/）
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_DIR="$(cd "${MODULE_DIR}/.." && pwd)"
COMPOSE_FILE="${MODULE_DIR}/deploy/docker-compose.full.yml"
OUT_DIR="${MODULE_DIR}/target/full-link"
JAR="${MODULE_DIR}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
JOB_JAR="${MODULE_DIR}/flink-trail-job/target/flink-trail-job-1.0.0.jar"

DURATION=90
RATE=40
PARALLELISM=4
FRESH=true
KEEP=false
SKIP_BUILD=false
VERIFY_MINUTES=0

for arg in "$@"; do
  case "$arg" in
    --duration=*) DURATION="${arg#*=}" ;;
    --rate=*) RATE="${arg#*=}" ;;
    --parallelism=*) PARALLELISM="${arg#*=}" ;;
    --fresh=*) FRESH="${arg#*=}" ;;
    --keep=*) KEEP="${arg#*=}" ;;
    --skip-build=*) SKIP_BUILD="${arg#*=}" ;;
    --verify-minutes=*) VERIFY_MINUTES="${arg#*=}" ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done

mkdir -p "${OUT_DIR}"

# Flink 1.17 不支持 JDK 17+ 的强封装；优先使用 JDK 11，其次 JDK 8
if [[ -z "${JAVA_HOME:-}" ]]; then
  for candidate in /usr/lib/jvm/java-11-openjdk-amd64 /usr/lib/jvm/java-8-openjdk-amd64; do
    if [[ -x "${candidate}/bin/java" ]]; then export JAVA_HOME="${candidate}"; break; fi
  done
fi
export PATH="${JAVA_HOME:-}/bin:${PATH}"

log() { echo -e "\n[$(date '+%H:%M:%S')] $*"; }

cleanup() {
  if [[ "${KEEP}" != "true" ]]; then
    log "停止并清理容器"
    docker compose -f "${COMPOSE_FILE}" down -v >/dev/null 2>&1 || true
  else
    log "保留容器（--keep=true），手工清理：docker compose -f ${COMPOSE_FILE} down -v"
  fi
}
trap cleanup EXIT

log "1/9 构建（skip-build=${SKIP_BUILD}）"
if [[ "${SKIP_BUILD}" != "true" ]]; then
  (cd "${MODULE_DIR}" && mvn -B -q -DskipTests install)
fi
[[ -f "${JAR}" && -f "${JOB_JAR}" ]] || { echo "缺少构建产物：${JAR} / ${JOB_JAR}"; exit 1; }

log "2/9 启动真实中间件"
if [[ "${FRESH}" == "true" ]]; then
  docker compose -f "${COMPOSE_FILE}" down -v >/dev/null 2>&1 || true
fi
docker compose -f "${COMPOSE_FILE}" up -d

log "3/9 等待 PostgreSQL / Kafka / Redis / Flink 就绪"
for i in $(seq 1 90); do
  pg_ok=$(docker inspect --format='{{.State.Health.Status}}' car-monit-pg 2>/dev/null || echo starting)
  kafka_ok=$(docker inspect --format='{{.State.Health.Status}}' car-monit-kafka 2>/dev/null || echo starting)
  redis_ok=$(docker inspect --format='{{.State.Health.Status}}' car-monit-redis 2>/dev/null || echo starting)
  flink_ok=$(curl -fsS http://127.0.0.1:8081/overview >/dev/null 2>&1 && echo healthy || echo starting)
  if [[ "${pg_ok}" == "healthy" && "${kafka_ok}" == "healthy" && "${redis_ok}" == "healthy" && "${flink_ok}" == "healthy" ]]; then
    echo "  全部就绪（${i}s）"; break
  fi
  if [[ "$i" == "90" ]]; then
    echo "等待超时：pg=${pg_ok} kafka=${kafka_ok} redis=${redis_ok} flink=${flink_ok}"
    docker compose -f "${COMPOSE_FILE}" ps
    docker compose -f "${COMPOSE_FILE}" logs --tail=50
    exit 1
  fi
  sleep 1
done

log "4/9 创建 Topic（6 分区，保证并行消费）"
docker exec car-monit-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
  --create --if-not-exists --topic device-raw-data --partitions 6 --replication-factor 1 >/dev/null
for topic in trail-invalid-dlq trail-late-events; do
  docker exec car-monit-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
    --create --if-not-exists --topic "${topic}" --partitions 3 --replication-factor 1 >/dev/null
done
docker exec car-monit-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 --list

log "5/9 播种路网字典"
java -Dfile.encoding=UTF-8 -jar "${JAR}" seed-dict \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01' \
  --jdbc-user=gaussdb --jdbc-password=gaussdb | tee "${OUT_DIR}/seed-dict.log"

log "6/9 提交 Flink 作业到真实集群"
GROUP_ID="flink-trail-full-$(date +%s)"
docker exec car-monit-flink-jm flink run -d \
  -c com.ruoyi.flink.job.TrailPipelineJob \
  /opt/flink/usrlib/flink-trail-job-1.0.0.jar \
  --kafka.bootstrap.servers=kafka:29092 \
  --kafka.group.id="${GROUP_ID}" \
  --jdbc.url='jdbc:postgresql://postgres:5432/ruoyi?currentSchema=jl_data01' \
  --jdbc.username=gaussdb \
  --jdbc.password=gaussdb \
  --jdbc.schema=jl_data01 \
  --job.parallelism="${PARALLELISM}" \
  --job.state.backend=hashmap \
  --job.checkpoint.dir=file:///opt/flink/checkpoints \
  --job.checkpoint.interval.ms=30000 \
  --job.checkpoint.min-pause.ms=10000 \
  --trail.publish.interval.ms=5000 \
  --trail.split.idle-close.ms=60000 \
  --trail.type.policy=cross-province \
  --sink.raw.enabled=true \
  --sink.raw.archive.enabled=true \
  --sink.outbox.enabled=true \
  --redis.enabled=true \
  --redis.host=redis \
  --redis.port=6379 | tee "${OUT_DIR}/submit.log"

for i in $(seq 1 60); do
  state=$(curl -fsS http://127.0.0.1:8081/jobs/overview 2>/dev/null \
    | python3 -c 'import json,sys; d=json.load(sys.stdin); print(" ".join(j["state"] for j in d["jobs"]))' 2>/dev/null || echo "")
  if echo "${state}" | grep -q "RUNNING"; then echo "  作业状态: ${state}"; break; fi
  if [[ "$i" == "60" ]]; then echo "作业未进入 RUNNING: ${state}"; exit 1; fi
  sleep 1
done

log "7/9 模拟器生产：duration=${DURATION}s rate=${RATE} trips/s"
java -Dfile.encoding=UTF-8 -Xmx1g -jar "${MODULE_DIR}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar" \
  --mode=produce \
  --bootstrap=127.0.0.1:9092 \
  --topic=device-raw-data \
  --duration="${DURATION}" \
  --rate="${RATE}" \
  --seed=20261202 \
  --time-scale=5 \
  --dup-rate=0.03 \
  --late-rate=0.06 \
  --late-seconds=45 2>&1 | tee "${OUT_DIR}/simulator.log"

log "8/9 等待轨迹闭合（30s）并校验"
sleep 30
set +e
java -Dfile.encoding=UTF-8 -Xmx1g -jar "${JAR}" verify \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01' \
  --jdbc-user=gaussdb --jdbc-password=gaussdb \
  --schema=jl_data01 --recent-minutes="${VERIFY_MINUTES}" --report="${OUT_DIR}/verify-report.txt" | tee "${OUT_DIR}/verify-console.log"
VERIFY_EXIT=${PIPESTATUS[0]}
set -e

log "9/9 采集作业/链路指标"
curl -fsS http://127.0.0.1:8081/jobs/overview > "${OUT_DIR}/flink-jobs.json" || true
JOB_ID=$(python3 -c 'import json;d=json.load(open("'"${OUT_DIR}"'/flink-jobs.json"));print(d["jobs"][0]["jid"] if d["jobs"] else "")' 2>/dev/null || echo "")
if [[ -n "${JOB_ID}" ]]; then
  curl -fsS "http://127.0.0.1:8081/jobs/${JOB_ID}/checkpoints" > "${OUT_DIR}/checkpoints.json" || true
  curl -fsS "http://127.0.0.1:8081/jobs/${JOB_ID}/vertices" > "${OUT_DIR}/vertices.json" || true
fi
docker exec car-monit-kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:29092 \
  --describe --group "${GROUP_ID}" > "${OUT_DIR}/consumer-group.txt" 2>&1 || true
docker exec car-monit-pg psql -U gaussdb -d ruoyi -c "
  SELECT 'trail' AS t, count(*) FROM jl_data01.zdata_trail_fitting
  UNION ALL SELECT 'archive', count(*) FROM jl_data01.ods_raw_event_archive
  UNION ALL SELECT 'outbox', count(*) FROM jl_data01.search_sync_outbox;
  SELECT trailtype, count(*), round(avg(array_length(trailpoints,1)),1) AS avg_points
  FROM jl_data01.zdata_trail_fitting GROUP BY trailtype ORDER BY trailtype;" \
  | tee "${OUT_DIR}/db-summary.txt"

java -Dfile.encoding=UTF-8 -Xmx1g -jar "${JAR}" map \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01' \
  --jdbc-user=gaussdb --jdbc-password=gaussdb \
  --schema=jl_data01 --out="${OUT_DIR}/trail-map-preview.html" --limit=40 || true

if [[ "${VERIFY_EXIT}" == "0" ]]; then
  echo -e "\n==== 全链路 PASS，产物目录：${OUT_DIR} ===="
else
  echo -e "\n==== 全链路 FAIL（verify exit=${VERIFY_EXIT}），请查看 ${OUT_DIR}/verify-console.log ===="
fi
exit "${VERIFY_EXIT}"

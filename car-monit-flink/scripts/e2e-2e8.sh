#!/usr/bin/env bash
# ============================================================================
# 2.8 亿数据集全链路实机测试（Kafka → Flink → GaussDB/PostgreSQL → Redis → ES → API）
#
# 与 full-link-test.sh 的差异：
#   - 复用已装载 2.8 亿行的 cmt-pg（compose 里的 postgres 服务不参与，避免误删数据卷）；
#   - 分阶段启动：core(Kafka/Redis) → flink(JM/TM) → es，按 8 GiB cgroup 上限切换；
#   - 每一步产物落在 docs/flink/evidence/<stamp>/，供报告引用。
#
# 用法：
#   ./scripts/e2e-2e8.sh --stage=chain      # Kafka→Flink→PG→Redis，含 11 项校验
#   ./scripts/e2e-2e8.sh --stage=es         # 停 Flink 后起 ES，回填 + 索引校验
#   ./scripts/e2e-2e8.sh --stage=all
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
COMPOSE="${MODULE_DIR}/deploy/docker-compose.e2e.yml"
TOOLS_JAR="${MODULE_DIR}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
SIM_JAR="${MODULE_DIR}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
JOB_JAR="${MODULE_DIR}/flink-trail-job/target/flink-trail-job-1.0.0.jar"
JDBC_URL='jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01'

STAGE=chain
DURATION=120
RECENT_MINUTES=15
RATE=40
PARALLELISM=4
STAMP="$(date +%Y%m%d-%H%M%S)"
EVIDENCE="${MODULE_DIR}/../docs/flink/evidence/${STAMP}-e2e-2e8"

for arg in "$@"; do
  case "$arg" in
    --stage=*) STAGE="${arg#*=}" ;;
    --duration=*) DURATION="${arg#*=}" ;;
    --rate=*) RATE="${arg#*=}" ;;
    --parallelism=*) PARALLELISM="${arg#*=}" ;;
    --recent-minutes=*) RECENT_MINUTES="${arg#*=}" ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done

mkdir -p "${EVIDENCE}"
log() { echo -e "\n[$(date '+%H:%M:%S')] $*" | tee -a "${EVIDENCE}/run.log"; }
psql_() { docker exec cmt-pg psql -U gaussdb -d ruoyi -v ON_ERROR_STOP=1 "$@"; }

wait_health() {
  local name="$1" tries="${2:-60}"
  for i in $(seq 1 "${tries}"); do
    local st
    st=$(docker inspect --format='{{.State.Health.Status}}' "${name}" 2>/dev/null || echo missing)
    [[ "${st}" == "healthy" ]] && { echo "  ${name} healthy (${i}s)"; return 0; }
    sleep 1
  done
  echo "  ${name} 未就绪"; return 1
}

# 删除并重建 topic。Kafka 的 delete 是异步的，固定 sleep 会撞上「create 时旧 topic 还在」，
# 报错又被吞掉，新作业就会在旧数据上重放（2026-12-07 实测 15.7 万消息重放导致大量迟到丢弃）。
rebuild_topics() {
  for topic in device-raw-data trail-invalid-dlq trail-late-events; do
    docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
      --delete --topic "${topic}" >/dev/null 2>&1
  done
  for i in $(seq 1 30); do
    LEFT=$(docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 --list 2>/dev/null \
      | grep -cE "device-raw-data|trail-invalid-dlq|trail-late-events" || true)
    [ "${LEFT}" = "0" ] && break
    sleep 2
  done
  docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
    --create --topic device-raw-data --partitions 6 --replication-factor 1 2>&1 | tee "${EVIDENCE}/topics.txt" | tail -1
  docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
    --create --topic trail-invalid-dlq --partitions 3 --replication-factor 1 >/dev/null 2>&1
  docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
    --create --topic trail-late-events --partitions 3 --replication-factor 1 >/dev/null 2>&1
  docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 --list \
    | tee -a "${EVIDENCE}/topics.txt"
}

stage_chain() {
  log "1/8 启动 Kafka + Redis"
  docker compose -f "${COMPOSE}" up -d kafka redis 2>&1 | tail -3
  # Flink 容器要访问宿主机上的 cmt-pg：把 PG 容器接入本编排网络，用容器名解析
  docker network connect car-monit-e2e_default cmt-pg 2>/dev/null || true
  wait_health cmt-kafka 90 || return 1
  wait_health cmt-redis 30 || return 1

  log "2/8 重建 topic（轮询等待删除生效，防历史消息重放）"
  rebuild_topics

  log "3/8 播种路网字典"
  java -Dfile.encoding=UTF-8 -jar "${TOOLS_JAR}" seed-dict \
    --jdbc-url="${JDBC_URL}" --jdbc-user=gaussdb --jdbc-password=gaussdb 2>&1 | tail -8 \
    | tee "${EVIDENCE}/seed-dict.log"

  log "4/8 提交 Flink 作业（parallelism=${PARALLELISM}）"
  docker compose -f "${COMPOSE}" --profile flink up -d 2>&1 | tail -3
  for i in $(seq 1 60); do
    curl -fsS http://127.0.0.1:8081/overview >/dev/null 2>&1 && break
    sleep 2
  done
  # 先清场再提交：旧作业若还在 RUNNING，TRUNCATE 过的数据会被它在途 JDBC 批次写回
  # （2026-12-07 实测：cancel 信号与 TM 的批量落库存在竞态，被清掉的轨迹会复活）。
  OLD_JOBS=$(curl -fsS http://127.0.0.1:8081/jobs/overview 2>/dev/null \
    | python3 -c "import json,sys;d=json.load(sys.stdin);print(' '.join(j['jid'] for j in d['jobs'] if j['state'] in ('RUNNING','RESTARTING')))" 2>/dev/null)
  for j in ${OLD_JOBS}; do
    log "  清理旧作业 ${j}"
    docker exec cmt-flink-jm flink cancel "${j}" >/dev/null 2>&1
  done
  if [ -n "${OLD_JOBS}" ]; then
    for i in $(seq 1 30); do
      LEFT=$(curl -fsS http://127.0.0.1:8081/jobs/overview 2>/dev/null \
        | python3 -c "import json,sys;d=json.load(sys.stdin);print(sum(1 for j in d['jobs'] if j['state'] in ('RUNNING','RESTARTING','CANCELLING')))" 2>/dev/null || echo 0)
      [ "${LEFT}" = "0" ] && break
      sleep 2
    done
    # 再留一拍给 TM 的在途 JDBC 批次落地，避免与后续 TRUNCATE/校验窗口竞态
    sleep 8
  fi
  GROUP_ID="flink-trail-2e8-$(date +%s)"
  echo "${GROUP_ID}" > "${EVIDENCE}/group-id.txt"
  docker exec cmt-flink-jm flink run -d \
    -c com.ruoyi.flink.job.TrailPipelineJob \
    /opt/flink/usrlib/flink-trail-job-1.0.0.jar \
    --kafka.bootstrap.servers=kafka:29092 \
    --kafka.group.id="${GROUP_ID}" \
    --jdbc.url='jdbc:postgresql://cmt-pg:5432/ruoyi?currentSchema=jl_data01' \
    --jdbc.username=gaussdb --jdbc.password=gaussdb --jdbc.schema=jl_data01 \
    --job.parallelism="${PARALLELISM}" --job.state.backend=hashmap \
    --job.checkpoint.dir=file:///opt/flink/checkpoints \
    --job.checkpoint.interval.ms=30000 --job.checkpoint.min-pause.ms=10000 \
    --trail.publish.interval.ms=5000 --trail.split.idle-close.ms=60000 \
    --trail.type.policy=cross-province \
    --sink.raw.enabled=true --sink.raw.archive.enabled=true --sink.outbox.enabled=true \
    --redis.enabled=true --redis.host=redis --redis.port=6379 2>&1 | tee "${EVIDENCE}/submit.log"

  for i in $(seq 1 60); do
    state=$(curl -fsS http://127.0.0.1:8081/jobs/overview 2>/dev/null \
      | python3 -c 'import json,sys;d=json.load(sys.stdin);print(" ".join(j["state"] for j in d["jobs"]))' 2>/dev/null || echo "")
    echo "${state}" | grep -q RUNNING && { log "作业状态: ${state}"; break; }
    [[ "$i" == "60" ]] && { log "作业未 RUNNING: ${state}"; return 1; }
    sleep 1
  done

  log "5/8 模拟器生产 ${DURATION}s @ ${RATE} trips/s"
  java -Dfile.encoding=UTF-8 -Xmx1g -jar "${SIM_JAR}" --mode=produce \
    --bootstrap=127.0.0.1:9092 --topic=device-raw-data \
    --duration="${DURATION}" --rate="${RATE}" --seed=20261202 --time-scale=5 \
    --dup-rate=0.03 --late-rate=0.06 --late-seconds=45 2>&1 | tail -20 \
    | tee "${EVIDENCE}/simulator.log"

  log "6/8 等待轨迹闭合（40s）"
  sleep 40

  log "7/8 11 项一致性校验（只校验本次运行窗口）"
  java -Dfile.encoding=UTF-8 -Xmx1500m -jar "${TOOLS_JAR}" verify \
    --jdbc-url="${JDBC_URL}" --jdbc-user=gaussdb --jdbc-password=gaussdb \
    --schema=jl_data01 --recent-minutes="${RECENT_MINUTES}" \
    --require-outbox-drained=false \
    --report="${EVIDENCE}/verify-report.txt" 2>&1 | tee "${EVIDENCE}/verify-console.log"
  local verify_exit=${PIPESTATUS[0]}

  log "8/8 采集运行态"
  curl -fsS http://127.0.0.1:8081/jobs/overview > "${EVIDENCE}/flink-jobs.json" 2>/dev/null || true
  local job_id
  job_id=$(python3 -c 'import json;d=json.load(open("'"${EVIDENCE}"'/flink-jobs.json"));print(d["jobs"][0]["jid"] if d["jobs"] else "")' 2>/dev/null || echo "")
  [[ -n "${job_id}" ]] && {
    curl -fsS "http://127.0.0.1:8081/jobs/${job_id}/checkpoints" > "${EVIDENCE}/checkpoints.json" 2>/dev/null || true
    curl -fsS "http://127.0.0.1:8081/jobs/${job_id}/vertices" > "${EVIDENCE}/vertices.json" 2>/dev/null || true
    echo "${job_id}" > "${EVIDENCE}/job-id.txt"
  }
  docker exec cmt-kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:29092 \
    --describe --group "${GROUP_ID}" > "${EVIDENCE}/consumer-group.txt" 2>&1 || true
  psql_ -c "
    SELECT 'trail_window' t, count(*) FROM jl_data01.zdata_trail_fitting WHERE extime > now() - interval '20 minutes'
    UNION ALL SELECT 'archive', count(*) FROM jl_data01.ods_raw_event_archive
    UNION ALL SELECT 'outbox', count(*) FROM jl_data01.search_sync_outbox;
    SELECT trailtype, count(*), round(avg(array_length(trailpoints,1)),1) avg_points,
           count(*) FILTER (WHERE envehicleid IS NULL) null_plate
    FROM jl_data01.zdata_trail_fitting WHERE extime > now() - interval '20 minutes' GROUP BY 1 ORDER BY 1;" \
    2>&1 | tee "${EVIDENCE}/db-summary.txt"
  docker exec cmt-redis redis-cli dbsize | tee "${EVIDENCE}/redis-dbsize.txt"

  java -Dfile.encoding=UTF-8 -jar "${TOOLS_JAR}" map \
    --jdbc-url="${JDBC_URL}" --jdbc-user=gaussdb --jdbc-password=gaussdb \
    --schema=jl_data01 --out="${EVIDENCE}/trail-map-preview.html" --limit=40 2>&1 | tail -2 || true

  log "链路阶段结束：verify exit=${verify_exit}，证据目录 ${EVIDENCE}"
  return "${verify_exit}"
}

# 对抗测试必须跑在「全新 Flink 作业」上，两个原因（2026-12-07 实测）：
# ① 作业 keyed state 里的轨迹聚合跨轮存活——同一车牌的新消息会并进上一轮的轨迹，
#    cleanup 清了 DB 也清不了 state，断言会读到上一轮的点；
# ② 作业 watermark 随消费推进——连续运行下「now-30min」这类用例时间戳全部迟到被丢。
# 因此本 stage 每次都 cancel 旧作业 → 清理对抗车牌数据 → 重建 topic → 提交新作业。
stage_adversarial() {
  log "1/6 启动中间件与 Flink 容器"
  docker compose -f "${COMPOSE}" up -d kafka redis 2>&1 | tail -2
  docker network connect car-monit-e2e_default cmt-pg 2>/dev/null || true
  wait_health cmt-kafka 90 || return 1
  docker compose -f "${COMPOSE}" --profile flink up -d 2>&1 | tail -2
  for i in $(seq 1 60); do
    curl -fsS http://127.0.0.1:8081/overview >/dev/null 2>&1 && break
    sleep 2
  done

  log "2/6 清理旧作业（等待完全终止，防在途批次写回）"
  OLD_JOBS=$(curl -fsS http://127.0.0.1:8081/jobs/overview 2>/dev/null \
    | python3 -c "import json,sys;d=json.load(sys.stdin);print(' '.join(j['jid'] for j in d['jobs'] if j['state'] in ('RUNNING','RESTARTING')))" 2>/dev/null)
  for j in ${OLD_JOBS}; do
    log "  cancel ${j}"
    docker exec cmt-flink-jm flink cancel "${j}" >/dev/null 2>&1
  done
  if [ -n "${OLD_JOBS}" ]; then
    for i in $(seq 1 30); do
      LEFT=$(curl -fsS http://127.0.0.1:8081/jobs/overview 2>/dev/null \
        | python3 -c "import json,sys;d=json.load(sys.stdin);print(sum(1 for j in d['jobs'] if j['state'] in ('RUNNING','RESTARTING','CANCELLING')))" 2>/dev/null || echo 0)
      [ "${LEFT}" = "0" ] && break
      sleep 2
    done
    sleep 8
  fi

  # 作业 CANCELED 不等于 slot 已释放：cancel 时 sink 的收尾 flush 可能长时间阻塞 task
  # 关闭线程（已在 sink 侧加 15s 限时，这里仍需兜底校验）。slot 不齐就重启 TM 强制回收。
  FREE=$(curl -fsS http://127.0.0.1:8081/taskmanagers 2>/dev/null \
    | python3 -c "import json,sys;d=json.load(sys.stdin);print(sum(t['freeSlots'] for t in d['taskmanagers']))" 2>/dev/null || echo 0)
  if [ "${FREE}" != "${PARALLELISM}" ]; then
    log "  freeSlots=${FREE} != ${PARALLELISM}，重启 TaskManager 回收僵尸 slot"
    docker restart cmt-flink-tm >/dev/null 2>&1
    sleep 20
  fi

  log "3/6 清理对抗车牌历史数据 + 重建 topic"
  python3 -c "import sys; sys.path.insert(0,'${MODULE_DIR}/scripts/adversarial'); from producer import cleanup_case_rows; cleanup_case_rows()"
  rebuild_topics

  log "4/6 提交全新 Flink 作业"
  GROUP_ID="flink-trail-adv-$(date +%s)"
  echo "${GROUP_ID}" > "${EVIDENCE}/group-id.txt"
  docker exec cmt-flink-jm flink run -d \
    -c com.ruoyi.flink.job.TrailPipelineJob \
    /opt/flink/usrlib/flink-trail-job-1.0.0.jar \
    --kafka.bootstrap.servers=kafka:29092 \
    --kafka.group.id="${GROUP_ID}" \
    --jdbc.url='jdbc:postgresql://cmt-pg:5432/ruoyi?currentSchema=jl_data01' \
    --jdbc.username=gaussdb --jdbc.password=gaussdb --jdbc.schema=jl_data01 \
    --job.parallelism="${PARALLELISM}" --job.state.backend=hashmap \
    --job.checkpoint.dir=file:///opt/flink/checkpoints \
    --job.checkpoint.interval.ms=30000 --job.checkpoint.min-pause.ms=10000 \
    --trail.publish.interval.ms=5000 --trail.split.idle-close.ms=60000 \
    --trail.type.policy=cross-province \
    --sink.raw.enabled=true --sink.raw.archive.enabled=true --sink.outbox.enabled=true \
    --redis.enabled=true --redis.host=redis --redis.port=6379 2>&1 | tail -2 \
    | tee "${EVIDENCE}/submit.log"
  for i in $(seq 1 60); do
    state=$(curl -fsS http://127.0.0.1:8081/jobs/overview 2>/dev/null \
      | python3 -c 'import json,sys;d=json.load(sys.stdin);print(" ".join(j["state"] for j in d["jobs"]))' 2>/dev/null || echo "")
    echo "${state}" | grep -q RUNNING && { log "  作业状态: ${state}"; break; }
    sleep 1
  done

  log "5/6 发送 11 个非毒丸用例并断言（全新作业上顺序发送不迟到）"
  python3 "${MODULE_DIR}/scripts/adversarial/producer.py" send-assert \
    2>&1 | tee "${EVIDENCE}/adversarial-cases.log" | grep -E '"passed"|summary|"wait"'

  log "6/6 毒丸用例（badtype/huge 隔离执行，验证作业不崩）"
  python3 "${MODULE_DIR}/scripts/adversarial/producer.py" send --case poison \
    2>&1 | tee "${EVIDENCE}/adversarial-poison-send.log" | grep '"case"'
  sleep 30
  python3 "${MODULE_DIR}/scripts/adversarial/producer.py" assert --case poison \
    2>&1 | tee "${EVIDENCE}/adversarial-poison-assert.log" | grep '"passed"'
  state=$(curl -fsS http://127.0.0.1:8081/jobs/overview 2>/dev/null \
    | python3 -c 'import json,sys;d=json.load(sys.stdin);print(",".join(j["state"] for j in d["jobs"]))' 2>/dev/null)
  log "  毒丸后作业状态: ${state}"
  echo "poison_later_job_state=${state}" | tee -a "${EVIDENCE}/adversarial-poison-assert.log"
  log "对抗阶段结束，证据目录 ${EVIDENCE}"
}

case "${STAGE}" in
  chain) stage_chain ;;
  adversarial) stage_adversarial ;;
  *) echo "未知 stage: ${STAGE}"; exit 2 ;;
esac

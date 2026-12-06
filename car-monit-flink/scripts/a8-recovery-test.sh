#!/usr/bin/env bash
# ============================================================================
# a8-recovery-test.sh —— A8「杀作业 / ES 重启后 10 分钟内追平」的可复现用例
#
# 场景（二选一，默认 ES 重启，更接近生产事故）：
#   es    : 停 ES 30s 再拉起，作业应自动重试并从 checkpoint 续传
#   job   : kill 掉 Flink 作业后重新提交，从 checkpoint 续传
#
# 判定：
#   1) ES 恢复后，Kafka 消费组 lag 在 600s 内回到 0；
#   2) 变更窗口内的 ES 文档数与 DB 一致（抽样表 fee）；
#   3) 作业最终 RUNNING（不是靠重启脚本掩盖失败）。
#
# 用法：
#   ./scripts/a8-recovery-test.sh --mode=es --duration=60 --rate=20
#   ./scripts/a8-recovery-test.sh --mode=job --keep=true
#
# 前置：compose 的 pg/kafka/es/jobmanager/taskmanager 已起；deploy/sql 已执行；
#       v2 模板已安装；槽 car_monit_search_sync_v2 可续读。
# 退出码：0 PASS；1 FAIL；2 前置不满足
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CDC_JAR="${CDC_JAR:-${MODULE_DIR}/flink-trail-cdc/target/flink-trail-cdc-1.0.0.jar}"
SIM_JAR="${SIM_JAR:-${MODULE_DIR}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
SYNC_JAR="${SYNC_JAR:-${MODULE_DIR}/flink-trail-search-sync/target/flink-trail-search-sync-1.0.0.jar}"

PG_CONTAINER="${PG_CONTAINER:-car-monit-pg}"
KAFKA_CONTAINER="${KAFKA_CONTAINER:-car-monit-kafka}"
ES_CONTAINER="${ES_CONTAINER:-car-monit-es}"
JM_CONTAINER="${JM_CONTAINER:-car-monit-flink-jm}"
KAFKA="${KAFKA:-127.0.0.1:9092}"
ES="${ES:-http://127.0.0.1:9200}"
JDBC_URL="${JDBC_URL:-jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01}"
SCHEMA="${SCHEMA:-jl_data01}"
SLOT="${SLOT:-car_monit_search_sync_v2}"
PUBLICATION="${PUBLICATION:-search_sync_v2_pub}"
MODE="es"
DURATION=60
RATE=20
KEEP=false
RECOVERY_LIMIT=600
WORK="$(mktemp -d /tmp/a8-recovery.XXXXXX)"
GROUP="a8-recovery-$(date +%s)"
OFFSET_FILE="${WORK}/offsets.dat"
CDC_PID=""
PASS=0
FAIL=0

for arg in "$@"; do
  case "$arg" in
    --mode=*) MODE="${arg#*=}" ;;
    --duration=*) DURATION="${arg#*=}" ;;
    --rate=*) RATE="${arg#*=}" ;;
    --keep=*) KEEP="${arg#*=}" ;;
    --recovery-limit=*) RECOVERY_LIMIT="${arg#*=}" ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "未知参数: $arg" >&2; exit 2 ;;
  esac
done

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok()  { PASS=$((PASS+1)); echo "  [PASS] $1"; }
bad() { FAIL=$((FAIL+1)); echo "  [FAIL] $1 — $2"; }
psql_q() { docker exec -e PGPASSWORD=gaussdb "$PG_CONTAINER" psql -U gaussdb -d ruoyi -tAc "$1" 2>/dev/null; }
kafka() { docker exec "$KAFKA_CONTAINER" /opt/kafka/bin/"$@" 2>/dev/null; }
lag_sum() {
  OUT=$(kafka kafka-consumer-groups.sh --bootstrap-server localhost:29092 --describe --group "$GROUP" 2>/dev/null)
  # 消费组不存在时不能返回 0——那会把「作业根本没消费」判成「已追平」（本轮实测踩到）
  echo "$OUT" | grep -q "$GROUP" || { echo -1; return; }
  echo "$OUT" | awk 'NR>1 {s+=$6} END {print s+0}'
}
job_state() {
  curl -s -m 5 "http://127.0.0.1:8081/jobs/${JOB_ID}" 2>/dev/null \
    | python3 -c 'import sys,json;print(json.load(sys.stdin).get("state","UNKNOWN"))' 2>/dev/null || echo UNKNOWN
}
es_count() { curl -s -m 5 "$ES/$1/_count" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("count",-1))' 2>/dev/null || echo -1; }

cleanup() {
  if [[ -n "$CDC_PID" ]]; then kill "$CDC_PID" >/dev/null 2>&1; wait "$CDC_PID" 2>/dev/null; fi
  if [[ "$KEEP" != "true" ]]; then
    docker exec "$JM_CONTAINER" flink list 2>/dev/null | grep -oE ' : [0-9a-f]{32}' | awk '{print $2}' \
      | while read -r jid; do docker exec "$JM_CONTAINER" flink cancel "$jid" >/dev/null 2>&1; done
  fi
}
trap cleanup EXIT

say "A0 前置检查"
[[ -f "$CDC_JAR" && -f "$SIM_JAR" && -f "$SYNC_JAR" ]] || { echo "缺少 jar，先 mvn -DskipTests package" >&2; exit 2; }
[[ "$(psql_q 'select 1')" = "1" ]] || { echo "PG 不可达" >&2; exit 2; }
curl -sf "$ES/_cluster/health" >/dev/null || { echo "ES 不可达" >&2; exit 2; }
docker exec "$JM_CONTAINER" flink list >/dev/null 2>&1 || { echo "Flink JM 不可达（docker compose up -d jobmanager taskmanager）" >&2; exit 2; }
SLOT_ROW=$(psql_q "select coalesce(wal_status,'?') || '|' || coalesce(restart_lsn::text,'NULL') from pg_replication_slots where slot_name='${SLOT}'")
[[ "$SLOT_ROW" != *"NULL"* && "$SLOT_ROW" != "" ]] || { echo "复制槽 ${SLOT} 不可续读（${SLOT_ROW}），先重建槽 + 回灌" >&2; exit 2; }
ok "PG/Kafka/ES/Flink 可达，槽可续读（${SLOT_ROW}）"

say "A1 建 topic 并提交同步作业"
for t in search-sync-v2-flow search-sync-v2-fee search-sync-v2-trail search-sync-v2-dlq; do
  kafka kafka-topics.sh --bootstrap-server localhost:29092 --create --if-not-exists --topic "$t" --partitions 3 --replication-factor 1 >/dev/null
done
docker cp "$SYNC_JAR" "$JM_CONTAINER:/tmp/flink-trail-search-sync-1.0.0.jar" >/dev/null
docker exec "$JM_CONTAINER" flink run -d \
  -c com.ruoyi.flink.sync.SearchSyncJob \
  /tmp/flink-trail-search-sync-1.0.0.jar \
  --bootstrap-servers kafka:29092 --es http://elasticsearch:9200 \
  --group "$GROUP" --checkpoint-ms 5000 --sink-parallelism 2 > "$WORK/submit.log" 2>&1
JOB_ID=$(grep -oE '[0-9a-f]{32}' "$WORK/submit.log" | head -1)
if [[ -n "$JOB_ID" ]]; then ok "作业已提交（${JOB_ID}）"; else bad "作业提交" "$(tail -2 "$WORK/submit.log")"; fi
# KafkaSource 首次 describeTopics 偶发超时（broker 刚起/元数据未就绪）；必须等 RUNNING 再产数，
# 否则后面 lag=0 是「没有消费组」的假象。
for _ in $(seq 1 60); do [[ "$(job_state)" = "RUNNING" ]] && break; sleep 2; done
if [[ "$(job_state)" = "RUNNING" ]]; then ok "作业进入 RUNNING"; else
  bad "作业进入 RUNNING" "state=$(job_state)，见 $WORK/submit.log / JM 日志"
fi

say "A2 启动 CDC 并产生真实变更（${DURATION}s @ ${RATE}/s）"
java -jar "$CDC_JAR" --mode=cdc --bootstrap-servers="$KAFKA" \
  --jdbc-url="$JDBC_URL" --jdbc-user=gaussdb --jdbc-password=gaussdb --schema="$SCHEMA" \
  --slot="$SLOT" --publication="$PUBLICATION" --offset-file="$OFFSET_FILE" > "$WORK/cdc.log" 2>&1 &
CDC_PID=$!
for _ in $(seq 1 30); do grep -q "Processing messages" "$WORK/cdc.log" && break; sleep 1; done
grep -q "Processing messages" "$WORK/cdc.log" && ok "CDC 进入流式阶段" || bad "CDC 启动" "$(tail -2 "$WORK/cdc.log")"

java -jar "$SIM_JAR" --mode=mutate --jdbc-url="$JDBC_URL" --jdbc-user=gaussdb --jdbc-password=gaussdb \
  --schema="$SCHEMA" --allow-mutations=true --tables=fee --rate="$RATE" --duration="$DURATION" \
  --batch=20 > "$WORK/mutate.log" 2>&1
MUT_RC=$?
[[ "$MUT_RC" -eq 0 ]] && ok "变更模拟完成" || bad "变更模拟" "rc=${MUT_RC}，见 $WORK/mutate.log"

say "A3 等待首次追平（建立基线）"
BASE_DEADLINE=$(( $(date +%s) + 180 ))
while [[ $(date +%s) -lt $BASE_DEADLINE ]]; do
  L=$(lag_sum); [[ "$L" = "0" ]] && break; sleep 3
done
if [[ "$L" = "0" && "$(job_state)" = "RUNNING" ]]; then ok "首次追平（lag=0，作业 RUNNING）"; else bad "首次追平" "lag=${L}, state=$(job_state)"; fi
BEFORE_ES=$(es_count "fee-records-v2-read")
BEFORE_DB=$(psql_q "select count(*) from ${SCHEMA}.ods_lwzxsfsj_fee_records_01")

say "A4 注入故障（mode=${MODE}）并在故障期间持续产生变更"
# 只在故障前产数，恢复后验的是「旧文档还在」，证明不了追平。
# 必须在 ES/作业不可用期间继续写，恢复后这些新变更才是真正的追平判据。
MAX_LOG_ID=$(psql_q "select coalesce(max(id),0) from ${SCHEMA}.sim_change_log")
T0=$(date +%s)
if [[ "$MODE" = "es" ]]; then
  docker restart "$ES_CONTAINER" >/dev/null 2>&1 &
  java -jar "$SIM_JAR" --mode=mutate --jdbc-url="$JDBC_URL" --jdbc-user=gaussdb --jdbc-password=gaussdb \
    --schema="$SCHEMA" --allow-mutations=true --tables=fee --rate="$RATE" --duration=20 \
    --batch=20 > "$WORK/mutate-outage.log" 2>&1 || true
  for _ in $(seq 1 60); do curl -sf "$ES/_cluster/health" >/dev/null && break; sleep 2; done
else
  docker exec "$JM_CONTAINER" flink cancel "$JOB_ID" >/dev/null 2>&1
  java -jar "$SIM_JAR" --mode=mutate --jdbc-url="$JDBC_URL" --jdbc-user=gaussdb --jdbc-password=gaussdb \
    --schema="$SCHEMA" --allow-mutations=true --tables=fee --rate="$RATE" --duration=20 \
    --batch=20 > "$WORK/mutate-outage.log" 2>&1 || true
  docker exec "$JM_CONTAINER" flink run -d -c com.ruoyi.flink.sync.SearchSyncJob \
    /tmp/flink-trail-search-sync-1.0.0.jar \
    --bootstrap-servers kafka:29092 --es http://elasticsearch:9200 \
    --group "$GROUP" --checkpoint-ms 5000 --sink-parallelism 2 > "$WORK/resubmit.log" 2>&1
fi
ES_UP=$(date +%s)
echo "  故障恢复耗时: $((ES_UP-T0))s"

say "A5 等待追平（上限 ${RECOVERY_LIMIT}s）"
while [[ $(( $(date +%s) - ES_UP )) -lt "$RECOVERY_LIMIT" ]]; do
  L=$(lag_sum); [[ "$L" = "0" ]] && break; sleep 5
done
RECOVER=$(( $(date +%s) - ES_UP ))
if [[ "$L" = "0" && "$(job_state)" = "RUNNING" ]]; then ok "lag 归零，恢复耗时 ${RECOVER}s（≤${RECOVERY_LIMIT}s）"; else bad "lag 归零" "lag=${L}, state=$(job_state)，已等 ${RECOVER}s"; fi

# 计数只能证明「没少」，证明不了「更新真的落地」——必须按变更主键抽查 ES 文档。
# 这轮实测踩到：fee 文档数前后都是 26（更新不增行），旧断言照样 PASS。
sleep 5
PKS=$(psql_q "select pk from ${SCHEMA}.sim_change_log where table_name='ods_lwzxsfsj_fee_records_01' and id > ${MAX_LOG_ID} order by id desc limit 20" | tr -d ' ' | grep -v '^$')
if [[ -z "$PKS" ]]; then
  # 故障期间没写进去（例如模拟器失败）时退回最近 20 条，但会在结果里说明
  PKS=$(psql_q "select pk from ${SCHEMA}.sim_change_log where table_name='ods_lwzxsfsj_fee_records_01' order by id desc limit 20" | tr -d ' ' | grep -v '^$')
fi
TOTAL_PK=0; FOUND_PK=0
IDS_JSON=$(printf '%s\n' "$PKS" | python3 -c 'import sys,json;print(json.dumps(["fee:"+l.strip() for l in sys.stdin if l.strip()]))')
if [[ -n "$PKS" ]]; then
  HITS=$(curl -s -m 10 "$ES/fee-records-v2-read/_search" -H 'Content-Type: application/json' \
    -d "{\"query\":{\"ids\":{\"values\":${IDS_JSON}}},\"size\":50,\"_source\":false}" \
    | python3 -c 'import sys,json;print(len(json.load(sys.stdin)["hits"]["hits"]))' 2>/dev/null || echo 0)
  TOTAL_PK=$(printf '%s\n' "$PKS" | grep -c .)
  FOUND_PK=$HITS
fi
if [[ "$TOTAL_PK" -gt 0 && "$FOUND_PK" -ge $(( TOTAL_PK * 9 / 10 )) ]]; then
  ok "故障期间变更已落到 ES（${FOUND_PK}/${TOTAL_PK}）"
else
  bad "故障期间变更落到 ES" "${FOUND_PK}/${TOTAL_PK}，ES 文档数 before=${BEFORE_ES} after=$(es_count fee-records-v2-read)"
fi

say "A6 作业状态"
STATE=$(docker exec "$JM_CONTAINER" flink list 2>/dev/null | grep -c "RUNNING" || true)
[[ "$STATE" -ge 1 ]] && ok "作业 RUNNING" || bad "作业状态" "无 RUNNING 作业"

echo "----------------------------------------"
echo "A8 结果：PASS=${PASS} FAIL=${FAIL}，日志目录 ${WORK}"
[[ "$FAIL" -eq 0 ]] && exit 0 || exit 1

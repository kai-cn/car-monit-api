#!/usr/bin/env bash
# ============================================================================
# 高吞吐背压测试：以远高于稳态的速率灌 Kafka，采样 lag/作业状态/内存，验证：
#   1) lag 峰值可观测；2) 停止生产后 lag 能回落到 0；3) 作业不因背压 OOM/失败。
#
# 前置：Kafka + Flink + 作业已运行；GROUP 为该作业的 Kafka group id。
# 用法：
#   GROUP=flink-trail-job-local-... ./scripts/backpressure-test.sh --rate=200 --duration=60
# ============================================================================
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAVA="${JAVA_BIN:-/usr/lib/jvm/java-11-openjdk-amd64/bin/java}"
SIM_JAR="${ROOT}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
KAFKA_BIN="${KAFKA_HOME:-/workspace/rt/kafka}/bin"
FLINK_HOME="${FLINK_HOME:-/workspace/rt/flink}"
RATE="${RATE:-200}"
DURATION="${DURATION:-60}"
GROUP="${GROUP:-}"
JOB_ID="${JOB_ID:-}"
PG=${PGDATABASE:-ruoyi}
OUT="${ROOT}/docs/flink/evidence/$(date +%Y%m%d-%H%M%S)-backpressure"
for arg in "$@"; do
  case "$arg" in
    --rate=*) RATE="${arg#*=}" ;;
    --duration=*) DURATION="${arg#*=}" ;;
    --group=*) GROUP="${arg#*=}" ;;
    --job=*) JOB_ID="${arg#*=}" ;;
    --out=*) OUT="${arg#*=}" ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done
[[ -z "${GROUP}" ]] && { echo "缺少 --group"; exit 2; }
mkdir -p "${OUT}"
LOG="${OUT}/backpressure.log"
export PGPASSWORD="${PGPASSWORD:-gaussdb}"
psql_() { psql -h 127.0.0.1 -U gaussdb -d "${PG}" -At -q "$@"; }
job_state() {
  [[ -z "${JOB_ID}" ]] && { echo unknown; return; }
  curl -s "http://127.0.0.1:8081/jobs/${JOB_ID}" | python3 -c "import sys,json;print(json.load(sys.stdin).get('state','unknown'))" 2>/dev/null
}
lag() {
  "${KAFKA_BIN}/kafka-consumer-groups.sh" --bootstrap-server 127.0.0.1:9092 --describe --group "${GROUP}" 2>/dev/null \
    | awk 'NR>1 {s+=$6} END {print s+0}'
}

before=$(psql_ -c "SELECT count(*) FROM jl_data01.ods_raw_event_archive;")
echo "start=$(date -Is) rate=${RATE} duration=${DURATION} group=${GROUP}" | tee "${LOG}"
"${JAVA}" -Xms128m -Xmx512m -XX:ActiveProcessorCount=2 -jar "${SIM_JAR}" --mode=produce \
  --bootstrap 127.0.0.1:9092 --topic device-raw-data \
  --rate "${RATE}" --duration "${DURATION}" --time-scale 30 --dup-rate 0.02 --late-rate 0.05 \
  > "${OUT}/producer.log" 2>&1 &
pid=$!
maxlag=0
while kill -0 "${pid}" 2>/dev/null; do
  l=$(lag); st=$(job_state)
  (( l > maxlag )) && maxlag=${l}
  echo "$(date +%H:%M:%S) lag=${l} job=${st}" | tee -a "${LOG}"
  sleep 5
done
wait "${pid}"
echo "producer_done=$(date -Is) max_lag=${maxlag}" | tee -a "${LOG}"

recover_start=$(date +%s)
for i in $(seq 1 36); do
  l=$(lag); st=$(job_state)
  echo "recover $(date +%H:%M:%S) lag=${l} job=${st}" | tee -a "${LOG}"
  [[ "${l}" == "0" ]] && break
  sleep 5
done
recover_s=$(( $(date +%s) - recover_start ))
after=$(psql_ -c "SELECT count(*) FROM jl_data01.ods_raw_event_archive;")
dup=$(psql_ -c "SELECT count(*) FROM (SELECT cid FROM jl_data01.zdata_trail_fitting GROUP BY cid HAVING count(*)>1) x;")
{
  echo "max_lag=${maxlag}"
  echo "recover_seconds=${recover_s}"
  echo "final_lag=$(lag)"
  echo "job_final=$(job_state)"
  echo "archive_delta=$((after-before))"
  echo "duplicate_cid=${dup}"
  echo "memory_events=$(tr '\n' ' ' < /sys/fs/cgroup/memory.events 2>/dev/null)"
} | tee "${OUT}/summary.txt"

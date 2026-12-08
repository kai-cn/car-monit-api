#!/usr/bin/env bash
# ============================================================================
# Flink TaskManager 重启恢复测试：
#   - 生产进行中 kill -9 TaskManager；
#   - 手动拉起 TaskManager；
#   - 验证作业从 checkpoint 恢复为 RUNNING、Kafka lag 回落、cid 不重复。
#
# 注意：Standalone Session 集群不会自动重启被 kill 的 TM 进程，本脚本显式重启它，
# 模拟「进程崩溃后由外部 supervisor 拉起」的生产场景。
# ============================================================================
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAVA="${JAVA_BIN:-/usr/lib/jvm/java-11-openjdk-amd64/bin/java}"
SIM_JAR="${ROOT}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
KAFKA_BIN="${KAFKA_HOME:-/workspace/rt/kafka}/bin"
FLINK_HOME="${FLINK_HOME:-/workspace/rt/flink}"
JOB_ID="${JOB_ID:-}"
GROUP="${GROUP:-}"
RATE="${RATE:-20}"
DURATION="${DURATION:-120}"
KILL_AFTER="${KILL_AFTER:-45}"
PG="${PGDATABASE:-ruoyi}"
OUT="${ROOT}/docs/flink/evidence/$(date +%Y%m%d-%H%M%S)-tm-restart"
for arg in "$@"; do
  case "$arg" in
    --job=*) JOB_ID="${arg#*=}" ;;
    --group=*) GROUP="${arg#*=}" ;;
    --rate=*) RATE="${arg#*=}" ;;
    --duration=*) DURATION="${arg#*=}" ;;
    --out=*) OUT="${arg#*=}" ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done
[[ -z "${JOB_ID}" ]] && { echo "缺少 --job"; exit 2; }
mkdir -p "${OUT}"
LOG="${OUT}/restart.log"
export PGPASSWORD="${PGPASSWORD:-gaussdb}"
psql_() { psql -h 127.0.0.1 -U gaussdb -d "${PG}" -At -q "$@"; }
job_state() { curl -s "http://127.0.0.1:8081/jobs/${JOB_ID}" | python3 -c "import sys,json;print(json.load(sys.stdin).get('state','unknown'))" 2>/dev/null; }
checkpoints() { curl -s "http://127.0.0.1:8081/jobs/${JOB_ID}/checkpoints" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('counts',{}))" 2>/dev/null; }
restored_count() { curl -s "http://127.0.0.1:8081/jobs/${JOB_ID}/checkpoints" | python3 -c "import sys,json;print(json.load(sys.stdin).get('counts',{}).get('restored',0))" 2>/dev/null; }
lag() { "${KAFKA_BIN}/kafka-consumer-groups.sh" --bootstrap-server 127.0.0.1:9092 --describe --group "${GROUP}" 2>/dev/null | awk 'NR>1 {s+=$6} END {print s+0}'; }

before=$(psql_ -c "SELECT count(*) FROM jl_data01.ods_raw_event_archive;")
restored_before=$(restored_count)
echo "start=$(date -Is) job=${JOB_ID} rate=${RATE}" | tee "${LOG}"
"${JAVA}" -Xms128m -Xmx512m -XX:ActiveProcessorCount=2 -jar "${SIM_JAR}" --mode=produce \
  --bootstrap 127.0.0.1:9092 --topic device-raw-data \
  --rate "${RATE}" --duration "${DURATION}" --time-scale 30 --dup-rate 0.0 --late-rate 0.0 \
  > "${OUT}/producer.log" 2>&1 &
producer=$!
sleep "${KILL_AFTER}"
tm_pid=$(ps -eo pid,args | awk '/[t]askexecutor/ {print $1; exit}')
if [[ -z "${tm_pid}" ]]; then
  echo "未找到 TaskManager 进程" | tee -a "${LOG}"; kill "${producer}" 2>/dev/null; exit 3
fi
echo "kill_tm=$(date -Is) pid=${tm_pid}" | tee -a "${LOG}"
kill -9 "${tm_pid}" 2>/dev/null
sleep 8
echo "after_kill job=$(job_state) checkpoints=$(checkpoints)" | tee -a "${LOG}"

setsid nohup env JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 "${FLINK_HOME}/bin/taskmanager.sh" start \
  > "${OUT}/tm-restart.log" 2>&1 < /dev/null &
restarted=$(date +%s)
state=""
recovered=false
# 不能只看 state==RUNNING：JM 心跳超时前旧状态仍是 RUNNING（心跳 60s 时尤甚）。
# 必须等到「至少从 checkpoint 恢复过一次」才说明故障转移真正发生。
for i in $(seq 1 60); do
  state=$(job_state)
  restored_now=$(restored_count)
  echo "wait $(date +%H:%M:%S) job=${state} restored=${restored_now} lag=$(lag)" | tee -a "${LOG}"
  if [[ "${state}" == "FAILED" ]]; then
    break
  fi
  if [[ "${state}" == "RUNNING" ]] && (( restored_now > restored_before )); then
    recovered=true
    break
  fi
  sleep 5
done
recover_s=$(( $(date +%s) - restarted ))
# 不要用裸 wait: 某些 shell/作业控制组合下即使子进程已退出也会一直阻塞。
# 用 kill -0 轮询，给生产者留出 DURATION+120s 的收尾窗口。
for i in $(seq 1 $((DURATION + 120))); do
  kill -0 "${producer}" 2>/dev/null || break
  sleep 1
done
kill "${producer}" 2>/dev/null || true
for i in $(seq 1 24); do
  l=$(lag)
  [[ "${l}" == "0" ]] && break
  sleep 5
done
after=$(psql_ -c "SELECT count(*) FROM jl_data01.ods_raw_event_archive;")
dup=$(psql_ -c "SELECT count(*) FROM (SELECT cid FROM jl_data01.zdata_trail_fitting GROUP BY cid HAVING count(*)>1) x;")
{
  echo "job_after_restart=${state}"
  echo "recovered_from_checkpoint=${recovered}"
  echo "recover_seconds=${recover_s}"
  echo "checkpoints=$(checkpoints)"
  echo "final_lag=$(lag)"
  echo "archive_delta=$((after-before))"
  echo "duplicate_cid=${dup}"
} | tee "${OUT}/summary.txt"
if [[ "${recovered}" != "true" ]]; then
  echo "FAIL: 重启后未观察到从 checkpoint 的故障转移（state=${state}，restored_before=${restored_before}）" >&2
  curl -s "http://127.0.0.1:8081/jobs/${JOB_ID}/exceptions" > "${OUT}/job-exceptions.json" 2>/dev/null || true
  exit 2
fi
if [[ "$(lag)" != "0" ]]; then
  echo "FAIL: 重启后 lag 未回落: $(lag)" >&2
  exit 3
fi

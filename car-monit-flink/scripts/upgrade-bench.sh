#!/usr/bin/env bash
# ============================================================================
# 组件升级基准：全链路造数吞吐（Kafka → Flink → PG19[/Redis]）
#
# 与 21 号文档的 COPY 基准互补：
#   * pg19-bench.sh  测「客户端 → PG」直连 COPY 吞吐（组件升级不参与该路径，作为对照组）；
#   * 本脚本测「生产者 → Kafka → Flink → PG」端到端造数吞吐（组件升级的作用面）。
#
# 口径（每轮）：
#   1) 复位基准行（归档 TRUNCATE；ODS 删 big_id > 基线最大值；轨迹删 extime >= 事件起点；outbox 按 created_at）；
#   2) 提交 Flink 作业（group.id 每轮唯一，startup=latest）；
#   3) 固定速率 produce D 秒；
#   4) 轮询 Kafka lag 与归档行数，lag 连续 2 次为 0 或超时即止；
#   5) 记录：发送事件数、落库事件数、ODS 行数、轨迹行数、outbox 行数、
#      生产速率、端到端吞吐（落库行数 / 生产+排空窗口）、归档时间窗吞吐、DLQ 数、CPU 采样。
#
# 用法：
#   ./scripts/upgrade-bench.sh --label baseline --rate 200 --duration 60 --reps 3 \
#       --out docs/flink/evidence/20261209-upgrade/baseline
#   ./scripts/upgrade-bench.sh --label flink221 --redis true ...
#
# 产物：<out>/runs.csv（每轮一行）+ rep<N>-produce.log + rep<N>-cpu.csv（每 2s 一次 docker stats）
#
# 依赖：cmt-kafka / cmt-flink-jm / cmt-flink-tm / cmt-redis / car-monit-pg19 已启动
#       （见 scripts/upgrade-stack.sh）。
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JAR="${JAR:-$ROOT/flink-trail-job/target/flink-trail-job-1.0.0.jar}"
SIM_JAR="${SIM_JAR:-$ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
JAVA_BIN="${JAVA_BIN:-java}"   # 模拟器已随 Flink 2.2.1 编到 class 61，必须 JDK 17+
PG_CONTAINER="${PG_CONTAINER:-car-monit-pg19}"
PG_DB="${PG_DB:-routechk2}"
PG_USER="${PG_USER:-gaussdb}"
FLINK_JM="${FLINK_JM:-cmt-flink-jm}"
KAFKA_CT="${KAFKA_CT:-cmt-kafka}"
TOPIC="${TOPIC:-device-raw-data}"
LABEL="run"
RATE=2000
DURATION=0
TRIPS=2000
REPS=3
PARALLELISM=2
REDIS_ENABLED=false
OUT_DIR=""
EVENT_START="${EVENT_START:-2026-12-10T12:00:00}"
DRAIN_TIMEOUT=420
SETTLE=30
WINDOW=60
EXTRA_JOB_ARGS=""

while [ $# -gt 0 ]; do
  case "$1" in
    --label) LABEL="$2"; shift 2;;
    --rate) RATE="$2"; shift 2;;
    --trips) TRIPS="$2"; shift 2;;
    --duration) DURATION="$2"; shift 2;;
    --reps) REPS="$2"; shift 2;;
    --parallelism) PARALLELISM="$2"; shift 2;;
    --redis) REDIS_ENABLED="$2"; shift 2;;
    --out) OUT_DIR="$2"; shift 2;;
    --jar) JAR="$2"; shift 2;;
    --sim-jar) SIM_JAR="$2"; shift 2;;
    --event-start) EVENT_START="$2"; shift 2;;
    --drain-timeout) DRAIN_TIMEOUT="$2"; shift 2;;
    --settle) SETTLE="$2"; shift 2;;
    --window) WINDOW="$2"; shift 2;;
    --extra) EXTRA_JOB_ARGS="$2"; shift 2;;
    *) echo "未知参数: $1" >&2; exit 2;;
  esac
done

OUT_DIR="${OUT_DIR:-$ROOT/runtime-logs/upgrade-bench/$LABEL}"
mkdir -p "$OUT_DIR"
CSV="$OUT_DIR/runs.csv"
[ -f "$CSV" ] || echo "ts,label,rep,rate_trips,produce_s,sent_events,archived,ods_rows,trail_rows,outbox_rows,dlq_rows,drain_s,total_s,produce_ev_s,e2e_ev_s,archive_window_s,archive_ev_s,cpu_flink_tm,cpu_pg,cpu_kafka,cpu_redis,parallelism,redis" > "$CSV"

say() { echo "[$(date +%H:%M:%S)] $*"; }
psql_q() { docker exec -i "$PG_CONTAINER" psql -U "$PG_USER" -d "$PG_DB" -tAc "$1" 2>/dev/null; }
psql_x() { docker exec -i "$PG_CONTAINER" psql -U "$PG_USER" -d "$PG_DB" -q -c "$1" >/dev/null 2>&1; }

# 基准底数（装载后固定不变），用于复位时区分「基线行」与「本轮新增行」
BASE_FILE="$OUT_DIR/base-max.txt"
if [ ! -f "$BASE_FILE" ]; then
  {
    for t in ods_rt_szdn_snapshot_flow_addcode ods_rt_szdn_snapshot_flow_provcapture_addcode \
             ods_rt_szdn_snapshot_flow_stationcapture_addcode ods_lwzxsfsj_fee_records_01 \
             ods_lwzxsfsj_fee_station_enter_01 ods_lwzxsfsj_fee_station_exit_01 \
             ods_szdn_province_border_vehicle_weight_newstructure ods_cxzt_fwqclls; do
      echo "$t=$(psql_q "SELECT coalesce(max(big_id),'0') FROM jl_data01.$t;")"
    done
  } > "$BASE_FILE"
fi
get_base() { grep "^$1=" "$BASE_FILE" | cut -d= -f2; }

reset_bench_rows() {
  psql_x "TRUNCATE jl_data01.ods_raw_event_archive;"
  psql_x "DELETE FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE big_id > '$(get_base ods_rt_szdn_snapshot_flow_addcode)';"
  psql_x "DELETE FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode WHERE big_id > '$(get_base ods_rt_szdn_snapshot_flow_provcapture_addcode)';"
  psql_x "DELETE FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode WHERE big_id > '$(get_base ods_rt_szdn_snapshot_flow_stationcapture_addcode)';"
  psql_x "DELETE FROM jl_data01.ods_lwzxsfsj_fee_records_01 WHERE big_id > '$(get_base ods_lwzxsfsj_fee_records_01)';"
  psql_x "DELETE FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01 WHERE big_id > '$(get_base ods_lwzxsfsj_fee_station_enter_01)';"
  psql_x "DELETE FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01 WHERE big_id > '$(get_base ods_lwzxsfsj_fee_station_exit_01)';"
  psql_x "DELETE FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure WHERE datauuid > '$(get_base ods_szdn_province_border_vehicle_weight_newstructure)';"
  psql_x "DELETE FROM jl_data01.ods_cxzt_fwqclls WHERE big_id > '$(get_base ods_cxzt_fwqclls)';"
  psql_x "DELETE FROM jl_data01.zdata_trail_fitting WHERE extime >= '${EVENT_START%T*}';"
  # outbox 用 TRUNCATE：created_at 是 DEFAULT now()，JDBC 会话时区为 UTC，
  # 用本地时间字符串过滤会漏删（实测 09:37Z vs 17:37+08），这里不依赖时区。
  psql_x "TRUNCATE jl_data01.search_sync_outbox;"
  psql_x "TRUNCATE jl_data01.search_sync_outbox_v2;"
}

count_rows() {
  psql_q "SELECT
    (SELECT count(*) FROM jl_data01.ods_raw_event_archive)
  + (SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode)
  + (SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode)
  + (SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode)
  + (SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01)
  + (SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01)
  + (SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01)
  + (SELECT count(*) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure)
  + (SELECT count(*) FROM jl_data01.ods_cxzt_fwqclls)
  + (SELECT count(*) FROM jl_data01.zdata_trail_fitting)
  + (SELECT count(*) FROM jl_data01.search_sync_outbox);"
}

group_lag() {
  docker exec "$KAFKA_CT" /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:29092 \
    --describe --group "$1" 2>/dev/null | awk 'NR>1 && $6 ~ /^[0-9]+$/ {s+=$6} END {print s+0}'
}

# CPU 采样：每 2s 抓一次 docker stats，写到 rep 级 CSV，跑完取各容器峰值。
# 之前 csv 里的 cpu_* 列是空的（函数定义了但没接上），文档里的 CPU 数字只能靠手工看，
# 没法复核；这里把它变成可复现的产物。
start_cpu_sampler() {
  local out="$1"
  echo "ts,container,cpu_percent" > "$out"
  ( while [ ! -f "${out}.stop" ]; do
      docker stats --no-stream --format '{{.Name}},{{.CPUPerc}}' 2>/dev/null \
        | while IFS= read -r line; do echo "$(date +%H:%M:%S),$line"; done >> "$out"
      sleep 2
    done ) &
  CPU_SAMPLER_PID=$!
}

stop_cpu_sampler() {
  local out="$1"
  touch "${out}.stop"
  wait "${CPU_SAMPLER_PID:-}" 2>/dev/null || true
  rm -f "${out}.stop"
}

max_cpu() {
  awk -F, -v n="$2" '$2==n {v=$3; gsub(/%/,"",v); if (v+0>m) m=v+0} END {printf "%.2f", m+0}' "$1"
}

submit_job() {
  local group="$1"
  docker cp "$JAR" "$FLINK_JM:/opt/flink/job.jar" >/dev/null 2>&1
  local out
  out=$(docker exec "$FLINK_JM" flink run -d -c com.ruoyi.flink.job.TrailPipelineJob /opt/flink/job.jar \
    --kafka.bootstrap.servers=kafka:29092 \
    --kafka.topic.raw="$TOPIC" \
    --kafka.group.id="$group" \
    --kafka.startup.mode=latest \
    --jdbc.url="jdbc:postgresql://pg19:5432/$PG_DB?currentSchema=jl_data01" \
    --jdbc.username="$PG_USER" --jdbc.password=gaussdb --jdbc.schema=jl_data01 \
    --job.parallelism="$PARALLELISM" \
    --job.checkpoint.dir=file:///opt/flink/checkpoints \
    --sink.raw.enabled=true \
    --redis.enabled="$REDIS_ENABLED" \
    --redis.host=redis \
    $EXTRA_JOB_ARGS 2>&1)
  echo "$out" | grep -oE '[0-9a-f]{32}' | head -1
}

wait_running() {
  local job="$1" state=""
  for i in $(seq 1 40); do
    state=$(curl -s "localhost:8081/jobs/$job" | grep -oE '"state":"[A-Z_]+"' | head -1 | cut -d'"' -f4)
    [ "$state" = "RUNNING" ] && { echo "$state"; return 0; }
    [ "$state" = "FAILED" ] && { echo "FAILED"; return 1; }
    sleep 2
  done
  echo "${state:-UNKNOWN}"; return 1
}

# 预检：清掉残留作业。被中断的上一轮（Ctrl-C / timeout）不会取消 flink run -d 提交的作业，
# 它会继续消费同一个 topic 并写同一批表，导致「两倍写入、吞吐腰斩」——本轮实测踩过。
STALE=$(curl -s localhost:8081/jobs/overview 2>/dev/null | python3 -c \
  "import json,sys; d=json.load(sys.stdin); print(' '.join(j['jid'] for j in d['jobs'] if j['state'] in ('RUNNING','RESTARTING')))" 2>/dev/null)
if [ -n "${STALE:-}" ]; then
  say "发现残留作业: $STALE，先取消"
  for jid in $STALE; do curl -s -X PATCH "localhost:8081/jobs/$jid?mode=cancel" >/dev/null; done
  for i in $(seq 1 30); do
    avail=$(curl -s localhost:8081/overview | grep -oE '"slots-available":[0-9]+' | cut -d: -f2)
    [ "${avail:-0}" -ge "$PARALLELISM" ] && break
    sleep 2
  done
fi

say "全链路造数基准: label=$LABEL rate=${RATE}trips/s duration=${DURATION}s reps=$REPS parallelism=$PARALLELISM redis=$REDIS_ENABLED"
say "jar=$JAR"
say "out=$OUT_DIR"

for rep in $(seq 1 "$REPS"); do
  JOB_BROKEN=0
  REP_START=$(date '+%Y-%m-%d %H:%M:%S')
  say "== rep $rep/$REPS 复位 =="
  reset_bench_rows "$REP_START"
  BASE_ROWS=$(count_rows)
  B_ARCH=$(psql_q "SELECT count(*) FROM jl_data01.ods_raw_event_archive;")
  B_ODS=$(psql_q "SELECT (SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode)+(SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode)+(SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode)+(SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01)+(SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01)+(SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01)+(SELECT count(*) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure)+(SELECT count(*) FROM jl_data01.ods_cxzt_fwqclls);")
  B_TRAIL=$(psql_q "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE extime >= '${EVENT_START%T*}';")
  B_OUTBOX=0
  GROUP="upgrade-bench-$LABEL-$rep-$(date +%s)"

  # 预建 topic 并等 leader 就绪：Kafka 自动建 topic 与 source 首次拉元数据存在竞态，
  # 会抛 UnknownTopicOrPartition 触发作业重启（startup=latest 会丢掉积压）。
  docker exec "$KAFKA_CT" /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
    --create --if-not-exists --topic "$TOPIC" --partitions 4 --replication-factor 1 >/dev/null 2>&1
  docker exec "$KAFKA_CT" /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
    --create --if-not-exists --topic trail-invalid-dlq --partitions 1 --replication-factor 1 >/dev/null 2>&1

  JOB_ID=$(submit_job "$GROUP")
  [ -n "$JOB_ID" ] || { say "作业提交失败"; exit 1; }
  STATE=$(wait_running "$JOB_ID") || { say "作业未 RUNNING: $STATE"; curl -s "localhost:8081/jobs/$JOB_ID/exceptions" | head -c 2000; exit 1; }
  say "作业 $JOB_ID $STATE，开始生产"

  SIMLOG="$OUT_DIR/rep${rep}-produce.log"
  CPU_LOG="$OUT_DIR/rep${rep}-cpu.csv"
  start_cpu_sampler "$CPU_LOG"
  TP0=$(date +%s)
  "$JAVA_BIN" -Xmx512m -Dfile.encoding=UTF-8 -jar "$SIM_JAR" --mode=produce \
    --bootstrap=127.0.0.1:9092 --topic="$TOPIC" \
    --rate="$RATE" --duration="$DURATION" --trips="$TRIPS" \
    --start="$EVENT_START" --time-scale=30 --dup-rate=0 --late-rate=0 \
    --seed=$((20261209 + rep)) > "$SIMLOG" 2>&1
  TP1=$(date +%s)
  SENT=$(grep -oE "sent=[0-9]+" "$SIMLOG" | tail -1 | cut -d= -f2)
  FAILED=$(grep -oE "failed=[0-9]+" "$SIMLOG" | tail -1 | cut -d= -f2)
  say "生产完成: sent=${SENT:-?} failed=${FAILED:-?} 用时 $((TP1-TP0))s"

  # 固定负载计时法：生产端一次灌入 ~8.4 万事件（远超消费能力），
  # 计时从生产开始到「归档达到发送量的 99%」为止（忽略最后一批 straggler），
  # 吞吐 = 归档数 / 计时。比「排空启发式」稳定，也比固定窗口更贴近真实造数耗时。
  DRAIN_START=$(date +%s)
  TARGET=$(( ${SENT:-0} * 99 / 100 ))
  CUR=0
  while :; do
    CUR=$(psql_q "SELECT count(*) FROM jl_data01.ods_raw_event_archive;")
    NOW=$(date +%s); ELAPSED=$((NOW-DRAIN_START))
    ST=$(curl -s "localhost:8081/jobs/$JOB_ID" | grep -oE '"state":"[A-Z_]+"' | head -1 | cut -d'"' -f4)
    if [ "$ST" != "RUNNING" ]; then
      say "作业状态变为 $ST，本轮作废"; JOB_BROKEN=1; break
    fi
    [ "${CUR:-0}" -ge "$TARGET" ] && break
    [ "$ELAPSED" -ge "$DRAIN_TIMEOUT" ] && { say "计时超时（archived=$CUR/$SENT）"; break; }
    sleep 1
  done
  [ "${JOB_BROKEN:-0}" = "1" ] && { stop_cpu_sampler "$CPU_LOG"; docker exec "$FLINK_JM" flink cancel "$JOB_ID" >/dev/null 2>&1; exit 3; }
  T1=$(date +%s)
  stop_cpu_sampler "$CPU_LOG"
  C_TM=$(max_cpu "$CPU_LOG" cmt-flink-tm)
  C_PG=$(max_cpu "$CPU_LOG" car-monit-pg19)
  C_K=$(max_cpu "$CPU_LOG" cmt-kafka)
  C_R=$(max_cpu "$CPU_LOG" cmt-redis)
  WINDOW_S=$((T1-TP0))
  say "达到 99% 用时 ${WINDOW_S}s（archived=$CUR/$SENT），等待 ${SETTLE}s 收尾轨迹"
  sleep "$SETTLE"
  T2=$(date +%s)
  STEADY_EV_S=$(( ${CUR:-0} / (WINDOW_S>0?WINDOW_S:1) ))
  DRAIN_S=$((T2-T1))

  A_ARCH=$(psql_q "SELECT count(*) FROM jl_data01.ods_raw_event_archive;")
  A_ODS=$(psql_q "SELECT (SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode)+(SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode)+(SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode)+(SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01)+(SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01)+(SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01)+(SELECT count(*) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure)+(SELECT count(*) FROM jl_data01.ods_cxzt_fwqclls);")
  A_TRAIL=$(psql_q "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE extime >= '${EVENT_START%T*}';")
  A_OUTBOX=$(psql_q "SELECT (SELECT count(*) FROM jl_data01.search_sync_outbox)+(SELECT count(*) FROM jl_data01.search_sync_outbox_v2);")

  ARCHIVED=$(( ${A_ARCH:-0} - ${B_ARCH:-0} ))
  ODS=$(( ${A_ODS:-0} - ${B_ODS:-0} ))
  TRAIL=$(( ${A_TRAIL:-0} - ${B_TRAIL:-0} ))
  OUTBOX=$(( ${A_OUTBOX:-0} - ${B_OUTBOX:-0} ))
  DLQ=$(docker exec "$KAFKA_CT" /opt/kafka/bin/kafka-run-class.sh kafka.tools.GetOffsetShell --bootstrap-server localhost:29092 --topic trail-invalid-dlq 2>/dev/null | awk -F: '{s+=$3} END{print s+0}')
  A_MIN=$WINDOW_S

  PRODUCE_S=$((TP1-TP0)); TOTAL_S=$((T2-TP0))
  PRODUCE_EV_S=$(( ${SENT:-0} / (PRODUCE_S>0?PRODUCE_S:1) ))
  E2E_EV_S=$STEADY_EV_S
  ARCH_EV_S=$STEADY_EV_S

  echo "$(date -Iseconds),$LABEL,$rep,$RATE,$PRODUCE_S,${SENT:-0},${ARCHIVED:-0},${ODS:-0},${TRAIL:-0},${OUTBOX:-0},${DLQ:-0},$DRAIN_S,$TOTAL_S,$PRODUCE_EV_S,$E2E_EV_S,${A_MIN:-0},$ARCH_EV_S,${C_TM:-0},${C_PG:-0},${C_K:-0},${C_R:-0},$PARALLELISM,$REDIS_ENABLED" >> "$CSV"
  say "rep $rep: sent=${SENT} archived=${ARCHIVED} ods=${ODS} trail=${TRAIL} outbox=${OUTBOX} dlq=${DLQ} | produce=${PRODUCE_EV_S}ev/s e2e=${E2E_EV_S}ev/s archive_window=${A_MIN}s→${ARCH_EV_S}ev/s"

  docker exec "$FLINK_JM" flink cancel "$JOB_ID" >/dev/null 2>&1 || true
  # 等 slot 完全释放：取消是异步的，立刻提交下一轮会 NoResourceAvailableException
  for i in $(seq 1 60); do
    ov=$(curl -s localhost:8081/overview 2>/dev/null)
    running=$(echo "$ov" | grep -oE '"jobs-running":[0-9]+' | cut -d: -f2)
    avail=$(echo "$ov" | grep -oE '"slots-available":[0-9]+' | cut -d: -f2)
    [ "${running:-1}" = "0" ] && [ "${avail:-0}" -ge 2 ] && break
    sleep 2
  done
done

say "完成: $CSV"

#!/usr/bin/env bash
# ============================================================================
# CDC → Outbox → Kafka → Flink → ES 验收脚本（对应 Spec §14.4 的 C1–C6）
#
# 为什么要有这个脚本：
#   §14.4 曾经写「A1–A9 每条对应 cdc-acceptance.sh 里的一个可执行用例」，但脚本根本不存在，
#   验收全靠手敲命令，于是「CDC 其实一条数据都没通」这种问题能一路混到复审。
#   这里把能自动化的部分固化下来，跑不通就非 0 退出。
#
# 用法：
#   ./scripts/cdc-acceptance.sh                       # 全跑，用默认连接
#   ./scripts/cdc-acceptance.sh --skip-es             # 只验到 Kafka（没有 ES 时）
#   PG_URL=... ES_URL=... KAFKA=... ./scripts/cdc-acceptance.sh
#
# 前置：PG(逻辑复制) + Kafka + ES 已就绪；deploy/sql/01..05 已执行；三张 v2 模板已安装。
# 退出码：0 = 全通过；1 = 有用例失败或断言条数不符；2 = 前置条件不满足
#
# 断言条数：带 ES 时 16 条，--skip-es 时 14 条。脚本末尾会自校验，
#   任何一条被 if 分支静默跳过（历史上 A4 的 `|| PENDING==0` 就是这种恒真分支）都会报错。
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

PG_HOST="${PG_HOST:-127.0.0.1}"
PG_PORT="${PG_PORT:-5432}"
PG_DB="${PG_DB:-ruoyi}"
PG_USER="${PG_USER:-gaussdb}"
PG_PASSWORD="${PG_PASSWORD:-gaussdb}"
SCHEMA="${SCHEMA:-jl_data01}"
ES_URL="${ES_URL:-http://127.0.0.1:9200}"
KAFKA="${KAFKA:-127.0.0.1:9092}"
CDC_JAR="${CDC_JAR:-${MODULE_DIR}/flink-trail-cdc/target/flink-trail-cdc-1.0.0.jar}"
TOOLS_JAR="${TOOLS_JAR:-${MODULE_DIR}/flink-trail-tools/target/flink-trail-tools-1.0.0.jar}"
SYNC_JAR="${SYNC_JAR:-${MODULE_DIR}/flink-trail-search-sync/target/flink-trail-search-sync-1.0.0.jar}"
SIM_JAR="${SIM_JAR:-${MODULE_DIR}/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
SLOT="${SLOT:-car_monit_search_sync_v2}"
PUBLICATION="${PUBLICATION:-search_sync_v2_pub}"
OFFSET_FILE="${OFFSET_FILE:-/tmp/cdc-acceptance-offsets.dat}"
SKIP_ES=false
WORK="$(mktemp -d /tmp/cdc-acceptance.XXXXXX)"
JDBC_URL="jdbc:postgresql://${PG_HOST}:${PG_PORT}/${PG_DB}"

for arg in "$@"; do
  case "$arg" in
    --skip-es) SKIP_ES=true ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "未知参数: $arg" >&2; exit 2 ;;
  esac
done

PASS=0
FAIL=0
declare -a RESULTS

say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok()   { PASS=$((PASS+1)); RESULTS+=("PASS  $1"); printf '  [PASS] %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); RESULTS+=("FAIL  $1  ($2)"); printf '  [FAIL] %s — %s\n' "$1" "$2"; }

# 宿主机没有 psql 时退回容器内执行（CI/开发机常见）
PG_CONTAINER="${PG_CONTAINER:-car-monit-pg}"
psql_q() {
  if command -v psql >/dev/null 2>&1; then
    PGPASSWORD="$PG_PASSWORD" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DB" -tAc "$1" 2>/dev/null
  else
    docker exec -e PGPASSWORD="$PG_PASSWORD" "$PG_CONTAINER" \
      psql -h 127.0.0.1 -p 5432 -U "$PG_USER" -d "$PG_DB" -tAc "$1" 2>/dev/null
  fi
}
kafka_offsets() {
  # 用 kafka 容器内的脚本；没有 docker 时退回宿主机 kafka-get-offsets.sh
  if command -v kafka-get-offsets.sh >/dev/null 2>&1; then
    kafka-get-offsets.sh --bootstrap-server "$KAFKA" --topic "$1" 2>/dev/null | awk -F: '{s+=$3} END{print s+0}'
  else
    docker exec car-monit-kafka bash -c "/opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server $KAFKA --topic $1" 2>/dev/null \
      | awk -F: '{s+=$3} END{print s+0}'
  fi
}
# 只读「本次运行新产生」的消息：从指定 offset 开始读 1 条，而不是 --from-beginning。
# 为什么要这样：--from-beginning --max-messages 1 拿到的是 topic 里最老的那条，
# 上一轮跑出来的旧事件照样能通过契约断言，等于 A3 从来没验过本轮产物（复审 M-2）。
kafka_consume_at() {
  local topic="$1" offset="$2"
  if command -v kafka-console-consumer.sh >/dev/null 2>&1; then
    timeout 70 kafka-console-consumer.sh --bootstrap-server "$KAFKA" --topic "$topic" \
      --partition 0 --offset "$offset" --max-messages 1 --timeout-ms 60000 2>/dev/null
  else
    timeout 75 docker exec car-monit-kafka bash -c "/opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server $KAFKA \
      --topic $topic --partition 0 --offset $offset --max-messages 1 --timeout-ms 60000" 2>/dev/null
  fi
}
wait_slot_idle() {
  # 上一个进程的 walsender 退出后 slot 才会释放；不等待就重连会报 "replication slot is active"
  for _ in $(seq 1 20); do
    [ "$(psql_q "select count(*) from pg_replication_slots where slot_name='${SLOT}' and active")" = "0" ] && return 0
    sleep 1
  done
  return 1
}

# ---------------------------------------------------------------------------
# C0 前置条件
# ---------------------------------------------------------------------------
say "C0 前置条件"
psql_q "select 1" >/dev/null || { echo "无法连接 PostgreSQL ${PG_HOST}:${PG_PORT}/${PG_DB}" >&2; exit 2; }
[ "$(psql_q "show wal_level")" = "logical" ] || { echo "wal_level 不是 logical，CDC 无法工作" >&2; exit 2; }
[ "$(psql_q "select count(*) from ${SCHEMA}.search_sync_outbox_v2")" != "" ] \
  || { echo "缺少 ${SCHEMA}.search_sync_outbox_v2，先执行 deploy/sql/05-outbox-v2.sql" >&2; exit 2; }
# 复制槽必须已由 deploy/sql/04-cdc-v2.sql 预建：缺槽时 Debezium 会自建并从当前 LSN 开流（静默丢数）
[ "$(psql_q "select count(*) from pg_replication_slots where slot_name='${SLOT}'")" = "1" ] \
  || { echo "缺少复制槽 ${SLOT}，先执行 deploy/sql/04-cdc-v2.sql（第 3.5 段）" >&2; exit 2; }
ok "PostgreSQL 可达且 wal_level=logical，outbox_v2 表存在，复制槽 ${SLOT} 已就绪"

[ -f "$CDC_JAR" ] || { echo "缺少 $CDC_JAR，先 mvn -DskipTests package" >&2; exit 2; }

# 三个 topic 必须存在：SearchSyncJob 订阅三个 topic，缺一个会在启动时报 UnknownTopicOrPartition
for t in search-sync-v2-flow search-sync-v2-fee search-sync-v2-trail; do
  if command -v kafka-topics.sh >/dev/null 2>&1; then
    kafka-topics.sh --bootstrap-server "$KAFKA" --create --if-not-exists --topic "$t" \
      --partitions 1 --replication-factor 1 >/dev/null 2>&1
  else
    docker exec car-monit-kafka bash -c "/opt/kafka/bin/kafka-topics.sh --bootstrap-server $KAFKA \
      --create --if-not-exists --topic $t --partitions 1 --replication-factor 1" >/dev/null 2>&1
  fi
done
ok "v2 topic 就绪（flow/fee/trail）"

# ---------------------------------------------------------------------------
# C1 CDC 采集能起来（用**已存在**的复制槽），且不会自建新槽
#    槽由 deploy/sql/04-cdc-v2.sql 第 3.5 段预建；这里每次删位点文件，验证「无位点文件也能从槽续读」
# ---------------------------------------------------------------------------
say "C1 CDC 采集启动（槽已存在、无位点文件）"
# 记录启动前的槽名集合：slot 名写错时 Debezium 会**静默自建**一个从当前 LSN 开始的槽
# （autocreate.mode 只管 publication，管不住 slot），backfill 期间的变更会永久丢失。
# 因此「运行后槽集合不变」是独立断言，不能靠「进入流式阶段」代替。
SLOTS_BEFORE=$(psql_q "select coalesce(string_agg(slot_name, ',' order by slot_name),'') from pg_replication_slots")
rm -f "$OFFSET_FILE"
java -jar "$CDC_JAR" --mode=cdc --bootstrap-servers="$KAFKA" \
  --jdbc-url="$JDBC_URL" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASSWORD" --schema="$SCHEMA" \
  --slot="$SLOT" --publication="$PUBLICATION" --offset-file="$OFFSET_FILE" \
  > "$WORK/cdc.log" 2>&1 &
CDC_PID=$!
cleanup() { kill "$CDC_PID" >/dev/null 2>&1; wait "$CDC_PID" 2>/dev/null; }
trap cleanup EXIT

for _ in $(seq 1 30); do
  grep -q "Processing messages" "$WORK/cdc.log" && break
  sleep 1
done
if grep -q "Processing messages" "$WORK/cdc.log"; then
  ok "CDC 引擎进入流式阶段"
else
  bad "CDC 引擎进入流式阶段" "$(grep -m1 -E 'ERROR|Exception' "$WORK/cdc.log" | cut -c1-160)"
fi

# 失败必须让进程退出（B-3）：引擎挂了进程还在，容器会一直 Up 而没数据。
# 这里必须带 else 分支——原来只有 if 没有 else，进程死了就一条断言都不记，条数对不上也看不出来。
if kill -0 "$CDC_PID" 2>/dev/null; then
  ok "CDC 进程存活（失败即退出由 assertAlive 保证，见 C6）"
else
  bad "CDC 进程存活" "进程已退出，见 $WORK/cdc.log"
fi

# 位点 LSN 超前于槽位时必须拒绝启动（跨环境搬位点文件的典型事故：静默跳过一段变更）。
# 这里直接构造一个「只含 lsn 字段」的位点文件——被测的是 CdcCaptureMain.readOffsetLsn + 比较逻辑，
# 不需要 Debezium 的完整序列化格式（不依赖它是否已 flush 过，用例才稳定）。
CFL=$(psql_q "select confirmed_flush_lsn::text from pg_replication_slots where slot_name='${SLOT}'")
if [ -n "$CFL" ]; then
  python3 - "$CFL" "$WORK/ahead-offsets.dat" <<'PY2'
import sys
hi, lo = sys.argv[1].split('/')
lsn = (int(hi, 16) << 32 | int(lo, 16)) + 100 * 1024 * 1024   # 比槽位超前 100MB
open(sys.argv[2], 'w', encoding='utf-8').write('{"lsn":%d}' % lsn)
PY2
  timeout 60 java -jar "$CDC_JAR" --mode=cdc --bootstrap-servers="$KAFKA" \
    --jdbc-url="$JDBC_URL" --jdbc-user="$PG_USER" --jdbc-password="$PG_PASSWORD" --schema="$SCHEMA" \
    --slot="$SLOT" --publication="$PUBLICATION" --offset-file="$WORK/ahead-offsets.dat" \
    > "$WORK/cdc-ahead.log" 2>&1
  AHEAD_RC=$?
  if [ "$AHEAD_RC" -ne 0 ] && grep -q "大于复制槽" "$WORK/cdc-ahead.log"; then
    ok "位点 LSN 超前于槽位时拒绝启动（rc=${AHEAD_RC}）"
  else
    bad "位点 LSN 超前于槽位时拒绝启动" "rc=${AHEAD_RC}，见 $WORK/cdc-ahead.log"
  fi
else
  bad "位点 LSN 超前于槽位时拒绝启动" "取不到 ${SLOT} 的 confirmed_flush_lsn"
fi

SLOTS_AFTER=$(psql_q "select coalesce(string_agg(slot_name, ',' order by slot_name),'') from pg_replication_slots")
if [ "$SLOTS_AFTER" = "$SLOTS_BEFORE" ]; then
  ok "未新建复制槽（slot 集合不变：${SLOTS_BEFORE:-<空>}）"
else
  bad "未新建复制槽" "槽集合由 [${SLOTS_BEFORE}] 变为 [${SLOTS_AFTER}]，说明 Debezium 自建了槽，会丢一段 WAL"
fi

# ---------------------------------------------------------------------------
# A2 真实变更被捕获并发出（不是进 DLQ）
# ---------------------------------------------------------------------------
say "C2 真实变更 → Kafka"
BEFORE_FEE=$(kafka_offsets search-sync-v2-fee)
BEFORE_DLQ=$(kafka_offsets search-sync-v2-dlq)
ROW=$(psql_q "select big_id from ${SCHEMA}.ods_lwzxsfsj_fee_records_01 limit 1")
if [ -z "$ROW" ]; then
  bad "A2 真实变更 → Kafka" "收费表没有数据，无法触发变更"
else
  psql_q "update ${SCHEMA}.ods_lwzxsfsj_fee_records_01 set payfee = coalesce(payfee,0) + 1 where big_id = '$ROW'" >/dev/null
  for _ in $(seq 1 20); do
    [ "$(kafka_offsets search-sync-v2-fee)" -gt "$BEFORE_FEE" ] && break
    sleep 1
  done
  AFTER_FEE=$(kafka_offsets search-sync-v2-fee)
  AFTER_DLQ=$(kafka_offsets search-sync-v2-dlq)
  if [ "$AFTER_FEE" -gt "$BEFORE_FEE" ]; then
    ok "变更进入 search-sync-v2-fee（${BEFORE_FEE} → ${AFTER_FEE}）"
  else
    bad "变更进入 search-sync-v2-fee" "offset 未增长，检查 $WORK/cdc.log"
  fi
  # 心跳每 10s 一条，若被当成变更会持续污染 DLQ（曾一天 8640 条）
  if [ "$AFTER_DLQ" -eq "$BEFORE_DLQ" ]; then
    ok "DLQ 未被心跳/正常变更污染（保持 ${BEFORE_DLQ}）"
  else
    bad "DLQ 未被心跳/正常变更污染" "DLQ 由 ${BEFORE_DLQ} 增至 ${AFTER_DLQ}"
  fi
fi

# ---------------------------------------------------------------------------
# A3 事件契约符合 v2（必须读本轮新产生的消息）
# ---------------------------------------------------------------------------
say "C3 事件契约"
MSG=$(kafka_consume_at search-sync-v2-fee "${BEFORE_FEE:-0}")
if [ -z "$MSG" ]; then
  bad "A3 事件契约" "offset ${BEFORE_FEE:-0} 处取不到本轮事件"
else
  echo "$MSG" > "$WORK/event.json"
  CONTRACT=$(python3 - "$WORK/event.json" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
need=["eventId","table","operation","primaryKey","sourceSeq","schemaVersion","payload"]
missing=[k for k in need if k not in d]
if missing: print("missing:"+",".join(missing)); raise SystemExit
if d["schemaVersion"]!=2: print("schemaVersion!=2"); raise SystemExit
if d["sourceSeq"]<=0: print("sourceSeq<=0"); raise SystemExit
if not isinstance(d["payload"],dict) or not d["payload"]: print("payload empty"); raise SystemExit
print("ok")
PY
)
  if [ "$CONTRACT" = "ok" ]; then
    ok "事件满足 v2 契约（schemaVersion=2、sourceSeq>0、payload 非空）"
  else
    bad "事件满足 v2 契约" "$CONTRACT"
  fi
fi

# ---------------------------------------------------------------------------
# A4 Outbox → relay → Kafka（轨迹不走 CDC，必须靠 relay）
#
# 三条断言各自独立，缺一不可：
#   ① 前置：必须有 PENDING 行，否则「PENDING 下降」是恒真的（复审 B-2/M-1）；
#   ② relay 真的把 PENDING 排空且进程正常（退出码 2 表示 relay 抛异常，见 CdcCaptureMain）；
#   ③ trail topic offset 真的增长了——只验库内状态会被「标记 SENT 但没发出去」骗过。
# ---------------------------------------------------------------------------
say "C4 Outbox relay"
BEFORE_TRAIL=$(kafka_offsets search-sync-v2-trail)
# 只看本轮新建的行（id > MAX_ID）：库里可能留着上一轮的 PENDING/FAILED 残行，
# 用全表计数会让「排空」和「已发送」两个断言被历史数据带偏（首版就被 2 条手测残行骗过）。
MAX_ID=$(psql_q "select coalesce(max(id),0) from ${SCHEMA}.search_sync_outbox_v2")
NEW_PENDING=$(psql_q "select count(*) from ${SCHEMA}.search_sync_outbox_v2 where id > ${MAX_ID} and status='PENDING'")
if [ "${NEW_PENDING:-0}" -lt 3 ]; then
  # 用模拟器造真实轨迹变更（改 trailtype / 重算 / 迟到插入 / 删除都会写 outbox），
  # 不手工 INSERT 假数据：那样验的是 SQL 而不是「sink/模拟器 → outbox → relay」这条链路。
  java -jar "$SIM_JAR" --mode=mutate --allow-mutations=true --tables=trail \
    --total=6 --rate=3 --jdbc-url="$JDBC_URL" --jdbc-user="$PG_USER" \
    --jdbc-password="$PG_PASSWORD" --schema="$SCHEMA" > "$WORK/mutate.log" 2>&1
  NEW_PENDING=$(psql_q "select count(*) from ${SCHEMA}.search_sync_outbox_v2 where id > ${MAX_ID} and status='PENDING'")
fi
if [ "${NEW_PENDING:-0}" -gt 0 ]; then
  ok "本轮新增 ${NEW_PENDING} 条 PENDING 待发（前置成立）"
else
  bad "本轮新增 PENDING 事件" "新增 0 条；轨迹表可能没有可变更的行，见 $WORK/mutate.log"
fi

java -jar "$CDC_JAR" --mode=outbox --bootstrap-servers="$KAFKA" \
  --jdbc-url="$JDBC_URL" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASSWORD" --schema="$SCHEMA" \
  > "$WORK/relay.log" 2>&1 &
RELAY_PID=$!
DRAINED=false
for _ in $(seq 1 30); do
  LEFT=$(psql_q "select count(*) from ${SCHEMA}.search_sync_outbox_v2 where id > ${MAX_ID} and status='PENDING'")
  if [ "${LEFT:-1}" = "0" ]; then
    DRAINED=true
    break
  fi
  sleep 1
done
kill "$RELAY_PID" >/dev/null 2>&1
wait "$RELAY_PID" 2>/dev/null
RELAY_RC=$?
AFTER_TRAIL=$(kafka_offsets search-sync-v2-trail)
NEW_SENT=$(psql_q "select count(*) from ${SCHEMA}.search_sync_outbox_v2 where id > ${MAX_ID} and status='SENT'")
NEW_FAILED=$(psql_q "select count(*) from ${SCHEMA}.search_sync_outbox_v2 where id > ${MAX_ID} and status='FAILED'")
# 0 = 自行退出；143 = 被上面这条 SIGTERM 结束（正常）；2 = relay 抛异常退出（CdcCaptureMain 显式 exit(2)）
# 另外必须真的 SENT 而不是 FAILED——把行标成 FAILED 也能让 PENDING 归零。
if [ "$DRAINED" = true ] && { [ "$RELAY_RC" -eq 0 ] || [ "$RELAY_RC" -eq 143 ]; } \
   && [ "${NEW_SENT:-0}" -gt 0 ] && [ "${NEW_FAILED:-1}" -eq 0 ]; then
  ok "relay 排空本轮 ${NEW_SENT} 条并全部 SENT（rc=${RELAY_RC}）"
else
  bad "relay 排空本轮 PENDING 并置 SENT" \
      "drained=${DRAINED} rc=${RELAY_RC} sent=${NEW_SENT:-?} failed=${NEW_FAILED:-?}，见 $WORK/relay.log"
fi
if [ "$AFTER_TRAIL" -gt "$BEFORE_TRAIL" ]; then
  ok "轨迹事件进入 search-sync-v2-trail（${BEFORE_TRAIL} → ${AFTER_TRAIL}）"
else
  bad "轨迹事件进入 search-sync-v2-trail" "offset 未增长，见 $WORK/relay.log"
fi

# ---------------------------------------------------------------------------
# A5 消费端写入 ES（外部版本 = sourceSeq）
# ---------------------------------------------------------------------------
if [ "$SKIP_ES" = true ]; then
  say "C5 ES 落库（--skip-es 跳过）"
else
  say "C5 ES 落库"
  if ! curl -sf -m 3 "$ES_URL" >/dev/null; then
    bad "ES 可达" "$ES_URL 无响应"
    bad "ES 文档存在且 _version == sourceSeq" "ES 不可达"
  else
    java -cp "$TOOLS_JAR:$SYNC_JAR" com.ruoyi.flink.sync.SearchSyncJob \
      --bootstrap-servers "$KAFKA" --es "$ES_URL" --group "cdc-acceptance-$(date +%s)" \
      > "$WORK/sync.log" 2>&1 &
    SYNC_PID=$!
    # 等一次 checkpoint 落地（默认 30s），再给它 10s 余量
    for _ in $(seq 1 50); do
      grep -q "flush 完成" "$WORK/sync.log" && break
      sleep 1
    done
    kill "$SYNC_PID" >/dev/null 2>&1; wait "$SYNC_PID" 2>/dev/null
    if grep -q "indexed=[1-9]" "$WORK/sync.log"; then
      ok "SearchSyncJob 写入 ES（$(grep -o 'indexed=[0-9]*' "$WORK/sync.log" | tail -1)）"
    else
      bad "SearchSyncJob 写入 ES" "$(grep -m1 -E 'ERROR|Exception' "$WORK/sync.log" | cut -c1-160)"
    fi
    DOC=$(python3 - "$WORK/event.json" "$ES_URL" <<'PY'
import json,sys,urllib.request
ev=json.load(open(sys.argv[1])); es=sys.argv[2]
idx={"fee":"fee-records-v2","snapshot":"snapshot-flow-v2","trail":"trail-fitting-v2"}[ev["table"]]
# 事件里的业务时间是 epoch ms，按 Asia/Shanghai 算月索引
import datetime,zoneinfo
ms=ev.get("eventTimeMillis") or int(datetime.datetime.fromisoformat(
    ev["eventTime"].replace("Z","+00:00")).timestamp()*1000)
month=datetime.datetime.fromtimestamp(ms/1000,zoneinfo.ZoneInfo("Asia/Shanghai")).strftime("%Y%m")
url=f"{es}/{idx}-{month}/_doc/{ev['table']}%3A{ev['primaryKey']}"
try:
    d=json.load(urllib.request.urlopen(url,timeout=5))
except Exception as e:
    print("error:"+str(e)); raise SystemExit
if not d.get("found"): print("not_found"); raise SystemExit
v=d.get("_version")
if v!=ev["sourceSeq"]: print(f"version_mismatch:{v}!={ev['sourceSeq']}"); raise SystemExit
print("ok")
PY
)
    if [ "$DOC" = "ok" ]; then
      ok "ES 文档存在且 _version == sourceSeq（外部版本生效）"
    else
      bad "ES 文档存在且 _version == sourceSeq" "$DOC"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# A6 失败可观测（两条独立路径，缺一不可）
#   ① SIGTERM：关闭钩子要能让引擎停下来（优雅停机不会卡在 drain）；
#   ② 引擎死亡但 JVM 不动：进程必须自己以非 0 退出（B-3 的核心，容器 restart 才能触发）。
#      用 --fail-after-ms 注入确定性故障，而不是杀进程——杀进程只验证了信号处理。
# ---------------------------------------------------------------------------
say "C6 失败可观测"
kill "$CDC_PID" >/dev/null 2>&1
for _ in $(seq 1 15); do kill -0 "$CDC_PID" 2>/dev/null || break; sleep 1; done
if kill -0 "$CDC_PID" 2>/dev/null; then
  bad "CDC 收到 SIGTERM 后退出" "15s 内未退出"
else
  ok "CDC 收到 SIGTERM 后退出（关闭钩子生效）"
fi

if wait_slot_idle; then
  java -jar "$CDC_JAR" --mode=cdc --bootstrap-servers="$KAFKA" \
    --jdbc-url="$JDBC_URL" \
    --jdbc-user="$PG_USER" --jdbc-password="$PG_PASSWORD" --schema="$SCHEMA" \
    --slot="$SLOT" --publication="$PUBLICATION" --offset-file="$OFFSET_FILE" \
    --fail-after-ms=5000 > "$WORK/cdc-fail.log" 2>&1 &
  FAIL_PID=$!
  FAIL_RC=""
  for _ in $(seq 1 30); do
    if ! kill -0 "$FAIL_PID" 2>/dev/null; then
      wait "$FAIL_PID" 2>/dev/null
      FAIL_RC=$?
      break
    fi
    sleep 1
  done
  if [ -n "$FAIL_RC" ] && [ "$FAIL_RC" -ne 0 ]; then
    ok "引擎死亡后进程以非 0 退出（rc=${FAIL_RC}）"
  else
    kill "$FAIL_PID" >/dev/null 2>&1; wait "$FAIL_PID" 2>/dev/null
    bad "引擎死亡后进程以非 0 退出" "30s 内未退出或 rc=0，见 $WORK/cdc-fail.log"
  fi
else
  bad "引擎死亡后进程以非 0 退出" "slot ${SLOT} 仍被占用，无法启动第二个采集进程"
fi

# ---------------------------------------------------------------------------
say "汇总"
printf '%s\n' "${RESULTS[@]}"
echo "----------------------------------------"
TOTAL=$((PASS+FAIL))
EXPECTED=$([ "$SKIP_ES" = true ] && echo 14 || echo 16)
echo "通过 ${PASS} 项，失败 ${FAIL} 项（共 ${TOTAL}/${EXPECTED}）；日志目录 ${WORK}"
if [ "$TOTAL" -ne "$EXPECTED" ]; then
  echo "断言条数不符：期望 ${EXPECTED}，实际 ${TOTAL}——有用例被静默跳过，按失败处理" >&2
  exit 1
fi
[ "$FAIL" -eq 0 ] || exit 1

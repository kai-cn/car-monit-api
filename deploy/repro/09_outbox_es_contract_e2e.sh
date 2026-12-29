#!/usr/bin/env bash
# ============================================================================
# P1-7 契约 v2 端到端：Outbox 中继 → Kafka → Flink SearchSyncJob → ES
#
# 验证目标（68 号 §6 P1-7 遗留）：
#   1) API OutboxRelayService 产出的事件报文必须是契约 v2
#      （schemaVersion=2 / operation / primaryKey / sourceSeq / eventTimeMillis），
#      Flink EventParseFunction 不再报 `invalid_event - bad operation=null`；
#   2) 同一 topic 上 Flink SearchSyncJob 与 API 内置 SearchSyncConsumer 双消费者并存，
#      ES 文档一致（U 落文档、D 按 _id 删除）；
#   3) DLQ topic 零新增消息。
#
# 隔离：使用独立 topic（默认 search-sync-e2e-v2 / search-sync-e2e-dlq）与独立消费组，
#       不污染线上 search-sync；验收库通过 07_swap_schema.sh 换到 jl_data01（uuid cid）。
#
# 用法：bash deploy/repro/09_outbox_es_contract_e2e.sh [结果输出文件]
# ============================================================================
set -euo pipefail

export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
KAFKA="${KAFKA:-127.0.0.1:9092}"
ES="${ES:-http://127.0.0.1:9200}"
TOPIC="${TOPIC:-search-sync-e2e-v2}"
DLQ="${DLQ:-search-sync-e2e-dlq}"
GROUP="flink-e2e-$(date +%s)"
API_GROUP="search-sync-e2e-api"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WORK="${WORK:-/tmp/outbox-es-e2e}"
OUT="${1:-$REPO/docs/flink/evidence/20261228-identity-v3/results/07_outbox_es_e2e.txt}"
JAVA="${JAVA_HOME:-/opt/jdks/jdk21}/bin/java"
SYNC_JAR="$REPO/car-monit-flink/flink-trail-search-sync/target/flink-trail-search-sync-1.0.0.jar"
TOOLS_JAR="$REPO/car-monit-flink/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
API_JAR="$REPO/pro-business-api/target/pro-business-api-1.0.jar"
mkdir -p "$WORK"

SYNC_PID=""
API_PID=""
cleanup() {
  [ -n "$SYNC_PID" ] && kill "$SYNC_PID" >/dev/null 2>&1 || true
  [ -n "$API_PID" ] && kill "$API_PID" >/dev/null 2>&1 || true
  wait >/dev/null 2>&1 || true
}
trap cleanup EXIT

log() { echo "$@" | tee -a "$WORK/result.txt"; }
: > "$WORK/result.txt"

log "== outbox→ES 契约 v2 端到端（OutboxRelay + Flink SearchSyncJob 双消费者） =="
log "时间: $(date -Iseconds)"

# ---------------------------------------------------------------------------
# 0) 前置：jar 存在
# ---------------------------------------------------------------------------
for f in "$SYNC_JAR" "$TOOLS_JAR" "$API_JAR"; do
  [ -f "$f" ] || { echo "缺少 $f，先 mvn -DskipTests package" >&2; exit 2; }
done

# ---------------------------------------------------------------------------
# 1) 独立 topic + 清空上一轮残留
# ---------------------------------------------------------------------------
for t in "$TOPIC" "$DLQ"; do
  # 先删后建：保证本轮断言看到的 DLQ/offset 只属于本轮
  docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$KAFKA" \
    --delete --topic "$t" >/dev/null 2>&1 || true
done
sleep 3
for t in "$TOPIC" "$DLQ"; do
  docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$KAFKA" \
    --create --if-not-exists --topic "$t" --partitions 1 --replication-factor 1 >/dev/null 2>&1 || true
done
log "topic: $TOPIC（DLQ: $DLQ）"

# ---------------------------------------------------------------------------
# 2) 验收 schema 换到 jl_data01（API SQL 硬编码 jl_data01 前缀，cid 必须是 uuid）
# ---------------------------------------------------------------------------
bash "$HERE/07_swap_schema.sh" swap >/dev/null
log "schema: $(psql "$PG" -Atc "select string_agg(nspname, ',' order by nspname) from pg_namespace where nspname in ('jl_data01','jl_identity','jl_legacy')")"

# ---------------------------------------------------------------------------
# 3) 造 5 条 outbox（4×U + 1×D），payload 留空由中继按主键回查
#    D 事件指向第 1 条轨迹，用来验证「先入 ES 再按 _id 删除」的真实墓碑语义。
# ---------------------------------------------------------------------------
BASE_ID=$(psql "$PG" -Atc "select coalesce(max(id),0) from jl_data01.search_sync_outbox")
psql "$PG" -v ON_ERROR_STOP=1 -q <<SQL
WITH picked AS (
  SELECT cid, extime, row_number() OVER (ORDER BY extime DESC, cid) AS rn
  FROM (
    SELECT cid, extime
    FROM jl_data01.zdata_trail_fitting
    WHERE extime >= now() - interval '400 days'
    ORDER BY extime DESC, cid
    LIMIT 4
  ) s
)
INSERT INTO jl_data01.search_sync_outbox
  (id, event_time, created_at, sent_at, table_name, op, schema_version, status, retry_count, event_id, pk, last_error, payload)
SELECT $BASE_ID + rn,
       extime,
       now(),
       NULL,
       2,     -- outbox_table: zdata_trail_fitting
       2,     -- outbox_op: 2=U
       2,     -- 契约版本
       0,     -- outbox_status: PENDING
       0,
       gen_random_uuid(),
       replace(cid::text, '-', ''),
       NULL,
       NULL
FROM picked;
SQL
# 5 号事件：D（删除第 1 条）
FIRST_PK=$(psql "$PG" -Atc "select pk from jl_data01.search_sync_outbox where id = $BASE_ID + 1")
psql "$PG" -v ON_ERROR_STOP=1 -q -c "
INSERT INTO jl_data01.search_sync_outbox
  (id, event_time, created_at, sent_at, table_name, op, schema_version, status, retry_count, event_id, pk, last_error, payload)
SELECT $BASE_ID + 5, event_time + interval '1 second', now(), NULL, 2, 3, 2, 0, 0, gen_random_uuid(), pk, NULL, NULL
FROM jl_data01.search_sync_outbox WHERE id = $BASE_ID + 1"
PSQL_CNT=$(psql "$PG" -Atc "select count(*) from jl_data01.search_sync_outbox where id > $BASE_ID")
log "outbox 新增: $PSQL_CNT 条（4×U + 1×D，D 指向 $FIRST_PK，payload 为空 → 中继回查）"
[ "$PSQL_CNT" = "5" ] || { echo "outbox 造数失败" >&2; exit 3; }

# 预置第 1 条轨迹的 ES 文档（验证 D 事件确实按 _id 删掉已有文档）
FIRST_MONTH=$(psql "$PG" -Atc "select to_char(event_time, 'YYYYMM') from jl_data01.search_sync_outbox where id = $BASE_ID + 1")
curl -s -X PUT "$ES/trail-fitting-v2-$FIRST_MONTH/_doc/$FIRST_PK?refresh=true" \
  -H 'Content-Type: application/json' \
  -d "{\"cid\":\"$FIRST_PK\",\"plate_norm\":\"预置-待删除\"}" >/dev/null
log "预置 ES 文档: trail-fitting-v2-$FIRST_MONTH/_doc/$FIRST_PK"

# ---------------------------------------------------------------------------
# 4) 起 Flink SearchSyncJob（独立消费组，从头读）
# ---------------------------------------------------------------------------
"$JAVA" -Xms256m -Xmx1024m -cp "$TOOLS_JAR:$SYNC_JAR" com.ruoyi.flink.sync.SearchSyncJob \
  --bootstrap-servers "$KAFKA" --topics "$TOPIC" --group "$GROUP" --es "$ES" \
  --dlq-topic "$DLQ" --sink-parallelism 2 > "$WORK/sync.log" 2>&1 &
SYNC_PID=$!
for _ in $(seq 1 60); do
  grep -q "提交作业 search-sync-v2" "$WORK/sync.log" && break
  sleep 2
done
grep -q "提交作业 search-sync-v2" "$WORK/sync.log" || { echo "Flink 作业未启动" >&2; tail -20 "$WORK/sync.log" >&2; exit 4; }
# 等 Flink MiniCluster 真正把 source/sink 任务拉起来（只看到「提交作业」时任务还没调度完，
# 此时立刻断言会读到空消费，实测会误判成「Flink 没消费」）
for _ in $(seq 1 90); do
  grep -q "es-bulk-sink: Writer" "$WORK/sync.log" && break
  sleep 2
done
# 再等 Kafka 侧确认消费组已分配分区（有成员 + 有当前位移）
for _ in $(seq 1 30); do
  docker exec cmt-kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server "$KAFKA" \
    --describe --group "$GROUP" 2>/dev/null | grep -q "$TOPIC" && break
  sleep 2
done
log "Flink SearchSyncJob: group=$GROUP（已分配分区）"

# ---------------------------------------------------------------------------
# 5) 起 API（中继 + 内置 SearchSyncConsumer，指向同一 topic）
# ---------------------------------------------------------------------------
env \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_URL="jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01&stringtype=unspecified" \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_USERNAME=postgres \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_PASSWORD="$PGPASSWORD" \
  TRAFFIC_INTERNAL_TOKEN="${TRAFFIC_INTERNAL_TOKEN:-cmt-internal-token-2026-opt2}" \
  TRAFFIC_AUTH_ENABLED=false \
  TRAFFIC_SYNC_ENABLED=true \
  TRAFFIC_SYNC_TOPIC="$TOPIC" \
  TRAFFIC_SYNC_GROUP_ID="$API_GROUP" \
  TRAFFIC_SYNC_POLL_INTERVAL_MS=2000 \
  SPRING_KAFKA_BOOTSTRAP_SERVERS="$KAFKA" \
  "$JAVA" -Xms384m -Xmx1024m -jar "$API_JAR" --server.port=9902 > "$WORK/api.log" 2>&1 &
API_PID=$!
ready=0
for _ in $(seq 1 90); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Internal-Token: ${TRAFFIC_INTERNAL_TOKEN:-cmt-internal-token-2026-opt2}" \
    "http://127.0.0.1:9902/api/v1/internal/base/feerecords/list?pageNum=1&pageSize=1" || true)
  if [ "$code" = "200" ]; then ready=1; break; fi
  sleep 2
done
[ "$ready" = "1" ] || { echo "API 未就绪" >&2; tail -30 "$WORK/api.log" >&2; exit 5; }
log "API: :9902（中继 + 消费者 group=$API_GROUP）"

# ---------------------------------------------------------------------------
# 6) 等 outbox 全部 SENT
# ---------------------------------------------------------------------------
sent=0
for _ in $(seq 1 60); do
  sent=$(psql "$PG" -Atc "select count(*) from jl_data01.search_sync_outbox o where o.id > $BASE_ID and o.status = (select code from jl_data01.opt2_code_map where domain='outbox_status' and raw_value='SENT' limit 1)")
  [ "$sent" = "5" ] && break
  sleep 2
done
log "outbox SENT: $sent/5"

# ---------------------------------------------------------------------------
# 7) 等 Flink 落 ES（等一次 checkpoint 刷盘）
# ---------------------------------------------------------------------------
python3 - "$PG" "$BASE_ID" "$ES" "$WORK" <<'PY' | tee -a "$WORK/result.txt"
import json, subprocess, sys, time, urllib.request, urllib.error
pg, base_id, es, work = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]

def psql(sql):
    return subprocess.run(["psql", pg, "-Atc", sql], capture_output=True, text=True,
                          env={"PGPASSWORD": "pg-test-2026", "PATH": "/usr/bin:/bin"}).stdout.strip()

rows = psql(f"select pk || '|' || op || '|' || to_char(event_time,'YYYYMM') from jl_data01.search_sync_outbox where id > {base_id} order by id")
items = [r.split("|") for r in rows.splitlines() if r]
assert len(items) == 5, items
deletes = [i for i in items if i[1] == "3"]
upserts = [i for i in items if i[1] != "3"]
del_pks = {i[0] for i in deletes}
survivors = [i for i in upserts if i[0] not in del_pks]   # U 且未被后续 D 覆盖的 3 条

def get(url):
    try:
        with urllib.request.urlopen(url, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, None

deadline = time.time() + 150
pending = {(pk, mon): False for pk, op, mon in survivors}
while time.time() < deadline and not all(pending.values()):
    for pk, op, mon in survivors:
        st, body = get(f"{es}/trail-fitting-v2-{mon}/_doc/{pk}")
        pending[(pk, mon)] = (st == 200)
    time.sleep(3)

ok_docs = sum(1 for v in pending.values() if v)
print(f"ES 文档（U 保留 3 条）: {ok_docs}/3 命中")
for pk, op, mon in survivors:
    st, body = get(f"{es}/trail-fitting-v2-{mon}/_doc/{pk}")
    src = (body or {}).get("_source", {})
    ver = (body or {}).get("_version")
    print(f"  - {pk} index=trail-fitting-v2-{mon} status={st} _version={ver} plate_norm={src.get('plate_norm')} point_count={src.get('point_count')}")

# 删除事件：预置文档必须已被按 _id 删除（404）
for pk, op, mon in deletes:
    st, _ = get(f"{es}/trail-fitting-v2-{mon}/_doc/{pk}")
    print(f"ES 删除（D 1 条）: {pk} index=trail-fitting-v2-{mon} status={st}（404=预置文档已按 _id 删除）")
PY

# ---------------------------------------------------------------------------
# 7b) 等 Flink 侧刷盘计数达标（indexed>=3、deleted>=1）
# ---------------------------------------------------------------------------
python3 - "$WORK/sync.log" <<'PY' | tee -a "$WORK/result.txt"
import re, sys, time
path = sys.argv[1]
deadline = time.time() + 120
idx = dele = 0
while time.time() < deadline:
    text = open(path, encoding="utf-8", errors="replace").read()
    idx = sum(int(m) for m in re.findall(r"indexed=(\d+)", text))
    dele = sum(int(m) for m in re.findall(r"deleted=(\d+)", text))
    if idx >= 3 and dele >= 1:
        break
    time.sleep(3)
print(f"Flink EsBulkSink 累计: indexed={idx}（期望>=3） deleted={dele}（期望>=1）")
PY

# ---------------------------------------------------------------------------
# 8) DLQ 断言 + Flink 日志断言
# ---------------------------------------------------------------------------
python3 - "$KAFKA" "$DLQ" "$WORK" <<'PY' | tee -a "$WORK/result.txt"
import subprocess, sys
kafka, dlq, work = sys.argv[1], sys.argv[2], sys.argv[3]
out = subprocess.run(["docker", "exec", "cmt-kafka", "/opt/kafka/bin/kafka-console-consumer.sh",
                      "--bootstrap-server", kafka, "--topic", dlq, "--from-beginning",
                      "--max-messages", "5", "--timeout-ms", "8000"],
                     capture_output=True, text=True).stdout.strip()
lines = [l for l in out.splitlines() if l.strip()]
print(f"DLQ 消息数: {len(lines)}（期望 0）")
for l in lines[:3]:
    print("  DLQ:", l[:200])
log = open(f"{work}/sync.log", encoding="utf-8", errors="replace").read()
bad = [l for l in log.splitlines() if "invalid_event" in l or "bad operation" in l]
print(f"Flink invalid_event 日志行: {len(bad)}（期望 0）")
for l in bad[:3]:
    print("  ", l[:200])
idx = [l for l in log.splitlines() if "indexed=" in l]
print(f"Flink 刷盘日志: {idx[-1][:160] if idx else '（未刷盘）'}")
PY

log "== 结论 =="
log "outbox SENT: $sent/5；断言见上（ES 3 文档保留 + 1 删除生效 + Flink indexed>=3/deleted>=1 + DLQ 0 + invalid_event 0）"

# 归档日志
mkdir -p "$(dirname "$OUT")/../logs"
cp "$WORK/sync.log" "$REPO/docs/flink/evidence/20261228-identity-v3/logs/07_flink_sync_v2_contract.log"
cp "$WORK/api.log"  "$REPO/docs/flink/evidence/20261228-identity-v3/logs/07_outbox_relay_api.log"
cp "$WORK/result.txt" "$OUT"

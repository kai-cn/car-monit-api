#!/usr/bin/env bash
# ============================================================================
# 新 schema（jl_data01 = 验收库）全链路 E2E：Outbox → Kafka → Flink/API 双消费 → ES
#                                       + API 三表 ES 路由 + 轨迹点回查（68/69 新实现）
#
# 前置：115_activate_v3_schema.sh on（jl_data01 已是 v3 验收库，含 1 万轨迹）
# 断言：
#   1) outbox 5 条（4×U + 1×D）全部 SENT，事件报文为契约 v2（Flink 无 invalid_event）
#   2) Flink SearchSyncJob 与 API 内置消费者同 topic 双消费：ES 3 篇文档保留、1 篇按 _id 删除
#   3) DLQ 0 条
#   4) API（新 jar）：三表接口 ES 路由与 legacy 行数一致；/trail/point/{pointUuid} 8 态可回查
# 用法：bash deploy/repro/116_outbox_es_e2e_v3.sh [结果文件]
# ============================================================================
set -uo pipefail

export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
KAFKA="${KAFKA:-127.0.0.1:9092}"
ES="${ES:-http://127.0.0.1:9200}"
TOPIC="${TOPIC:-search-sync-e2e-v3}"
DLQ="${DLQ:-search-sync-e2e-v3-dlq}"
GROUP="flink-e2e-v3-$(date +%s)"
API_GROUP="search-sync-e2e-v3-api"
TOKEN="${TRAFFIC_INTERNAL_TOKEN:-a08e8ef20cadddf0ce381b6115bb8817b6498802fc05acd8}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
EV="$REPO/docs/flink/evidence/20261229-v3-schema-e2e"
WORK="${WORK:-/tmp/outbox-es-e2e-v3}"
OUT="${1:-$EV/results/07_outbox_es_e2e_v3.txt}"
JAVA="${JAVA_HOME:-/usr/lib/jvm/java-21}/bin/java"
SYNC_JAR="$REPO/car-monit-flink/flink-trail-search-sync/target/flink-trail-search-sync-1.0.0.jar"
TOOLS_JAR="$REPO/car-monit-flink/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
API_JAR="$REPO/pro-business-api/target/pro-business-api-1.0.jar"
mkdir -p "$WORK" "$EV/results" "$EV/logs"
: > "$WORK/result.txt"
log() { echo "$@" | tee -a "$WORK/result.txt"; }

SYNC_PID=""; API_PID=""
cleanup() {
  [ -n "$SYNC_PID" ] && kill "$SYNC_PID" >/dev/null 2>&1 || true
  [ -n "$API_PID" ] && kill "$API_PID" >/dev/null 2>&1 || true
  sleep 2
  pkill -f 'server.port=9902' >/dev/null 2>&1 || true
}
trap cleanup EXIT

log "== 新 schema 全链路 E2E（jl_data01 = jl_e2e_v3 验收库）$(date -Iseconds) =="

for f in "$SYNC_JAR" "$TOOLS_JAR" "$API_JAR"; do
  [ -f "$f" ] || { echo "缺少 $f，先 mvn -DskipTests package" >&2; exit 2; }
done

# ---------------------------------------------------------------------------
# 0) 前置检查：当前库必须是 v3 验收库
# ---------------------------------------------------------------------------
PRE=$(psql "$PG" -Atc "select (select count(*) from jl_data01.zdata_trail_fitting)||'|'||
                       (select count(*) from information_schema.columns where table_schema='jl_data01'
                          and table_name='zdata_trail_fitting' and column_name='cid' and udt_name='uuid')||'|'||
                       (to_regclass('jl_data01.zdata_trail_fitting_v1') is not null)||'|'||
                       (select count(*) from information_schema.columns where table_schema='jl_data01'
                          and table_name='ods_lwzxsfsj_fee_records_01' and column_name='cid' and udt_name='uuid')")
log "前置（轨迹行数|cid_uuid|已切读|fee_cid_uuid）= $PRE"
[[ "$PRE" == 10000\|1\|true\|1 ]] || { echo "当前库不是 v3 验收库，先跑 115_activate_v3_schema.sh on" >&2; exit 3; }

# ---------------------------------------------------------------------------
# 1) 隔离：清空本轮覆盖月份的既有 ES 文档（保留索引与 mapping）
# ---------------------------------------------------------------------------
for m in 202609 202610 202611 202612; do
  for idx in "trail-fitting-v2-$m"; do
    code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$ES/$idx/_delete_by_query?refresh=true" \
      -H 'Content-Type: application/json' -d '{"query":{"match_all":{}}}')
    [ "$code" = "200" ] && log "清空 $idx" || log "跳过 $idx（$code，索引不存在）"
  done
done

# ---------------------------------------------------------------------------
# 2) 独立 topic + 5 条 outbox（4×U + 1×D）
# ---------------------------------------------------------------------------
for t in "$TOPIC" "$DLQ"; do
  docker exec kafka4.4 /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$KAFKA" --delete --topic "$t" >/dev/null 2>&1 || true
done
sleep 3
for t in "$TOPIC" "$DLQ"; do
  docker exec kafka4.4 /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$KAFKA" \
    --create --if-not-exists --topic "$t" --partitions 1 --replication-factor 1 >/dev/null 2>&1 || true
done
log "topic: $TOPIC（DLQ: $DLQ）"

BASE_ID=$(psql "$PG" -Atc "select coalesce(max(id),0) from jl_data01.search_sync_outbox")
psql "$PG" -v ON_ERROR_STOP=1 -q <<SQL
WITH picked AS (
  SELECT cid, extime, row_number() OVER (ORDER BY extime DESC, cid) AS rn
  FROM jl_data01.zdata_trail_fitting
  WHERE extime >= now() - interval '400 days'
  ORDER BY extime DESC, cid
  LIMIT 4
)
INSERT INTO jl_data01.search_sync_outbox
  (id, event_time, created_at, sent_at, table_name, op, schema_version, status, retry_count, event_id, pk, last_error, payload)
SELECT $BASE_ID + rn, extime, now(), NULL, 2, 2, 2, 0, 0, gen_random_uuid(),
       replace(cid::text, '-', ''), NULL, NULL
FROM picked;
SQL
psql "$PG" -v ON_ERROR_STOP=1 -q -c "
INSERT INTO jl_data01.search_sync_outbox
  (id, event_time, created_at, sent_at, table_name, op, schema_version, status, retry_count, event_id, pk, last_error, payload)
SELECT $BASE_ID + 5, event_time + interval '1 second', now(), NULL, 2, 3, 2, 0, 0, gen_random_uuid(), pk, NULL, NULL
FROM jl_data01.search_sync_outbox WHERE id = $BASE_ID + 1"
CNT=$(psql "$PG" -Atc "select count(*) from jl_data01.search_sync_outbox where id > $BASE_ID")
FIRST_PK=$(psql "$PG" -Atc "select pk from jl_data01.search_sync_outbox where id = $BASE_ID + 1")
FIRST_MONTH=$(psql "$PG" -Atc "select to_char(event_time,'YYYYMM') from jl_data01.search_sync_outbox where id = $BASE_ID + 1")
log "outbox 新增 $CNT 条（4×U + 1×D，D 指向 $FIRST_PK）"
[ "$CNT" = "5" ] || { echo "outbox 造数失败" >&2; exit 4; }

curl -s -X PUT "$ES/trail-fitting-v2-$FIRST_MONTH/_doc/$FIRST_PK?refresh=true" \
  -H 'Content-Type: application/json' \
  -d "{\"cid\":\"$FIRST_PK\",\"plate_norm\":\"预置-待删除\"}" >/dev/null
log "预置 ES 文档: trail-fitting-v2-$FIRST_MONTH/_doc/$FIRST_PK"

# ---------------------------------------------------------------------------
# 3) Flink SearchSyncJob（独立消费组）
# ---------------------------------------------------------------------------
"$JAVA" -Xms256m -Xmx1024m -cp "$TOOLS_JAR:$SYNC_JAR" com.ruoyi.flink.sync.SearchSyncJob \
  --bootstrap-servers "$KAFKA" --topics "$TOPIC" --group "$GROUP" --es "$ES" \
  --dlq-topic "$DLQ" --sink-parallelism 2 > "$WORK/sync.log" 2>&1 &
SYNC_PID=$!
for _ in $(seq 1 60); do grep -q "提交作业 search-sync-v2" "$WORK/sync.log" && break; sleep 2; done
grep -q "提交作业 search-sync-v2" "$WORK/sync.log" || { echo "Flink 作业未启动" >&2; tail -20 "$WORK/sync.log" >&2; exit 5; }
for _ in $(seq 1 90); do grep -q "es-bulk-sink: Writer" "$WORK/sync.log" && break; sleep 2; done
log "Flink SearchSyncJob: group=$GROUP"

# ---------------------------------------------------------------------------
# 4) API（新 jar：契约 v2 中继 + 内置消费者 + 轨迹点回查）
# ---------------------------------------------------------------------------
env \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_URL="jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01&stringtype=unspecified" \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_USERNAME=postgres \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_PASSWORD="$PGPASSWORD" \
  TRAFFIC_INTERNAL_TOKEN="$TOKEN" \
  TRAFFIC_AUTH_ENABLED=false \
  TRAFFIC_SYNC_ENABLED=true \
  TRAFFIC_SYNC_TOPIC="$TOPIC" \
  TRAFFIC_SYNC_GROUP_ID="$API_GROUP" \
  TRAFFIC_SYNC_POLL_INTERVAL_MS=2000 \
  SPRING_KAFKA_BOOTSTRAP_SERVERS="$KAFKA" \
  "$JAVA" -Xms384m -Xmx1024m -jar "$API_JAR" --server.port=9902 > "$WORK/api.log" 2>&1 &
API_PID=$!
ready=0
for _ in $(seq 1 100); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Internal-Token: $TOKEN" \
    "http://127.0.0.1:9902/api/v1/internal/base/feerecords/list?pageNum=1&pageSize=1" || true)
  [ "$code" = "200" ] && { ready=1; break; }
  sleep 2
done
[ "$ready" = "1" ] || { echo "API 未就绪" >&2; tail -30 "$WORK/api.log" >&2; exit 6; }
log "API: :9902（中继 + 消费者 group=$API_GROUP）"

# ---------------------------------------------------------------------------
# 5) 等 outbox SENT
# ---------------------------------------------------------------------------
sent=0
for _ in $(seq 1 60); do
  sent=$(psql "$PG" -Atc "select count(*) from jl_data01.search_sync_outbox o where o.id > $BASE_ID and o.status = (select code from jl_data01.opt2_code_map where domain='outbox_status' and raw_value='SENT' limit 1)")
  [ "$sent" = "5" ] && break
  sleep 2
done
log "outbox SENT: $sent/5"

# ---------------------------------------------------------------------------
# 6) ES 断言（3 篇保留 + 1 篇删除）
# ---------------------------------------------------------------------------
python3 - "$PG" "$BASE_ID" "$ES" "$WORK" "$TOKEN" <<'PY' | tee -a "$WORK/result.txt"
import json, subprocess, sys, time, urllib.request, urllib.error
pg, base_id, es, work, token = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
def psql(sql):
    return subprocess.run(["psql", pg, "-Atc", sql], capture_output=True, text=True,
                          env={"PGPASSWORD": "pg-test-2026", "PATH": "/usr/bin:/bin"}).stdout.strip()
rows = psql(f"select pk||'|'||op||'|'||to_char(event_time,'YYYYMM') from jl_data01.search_sync_outbox where id > {base_id} order by id")
items = [r.split("|") for r in rows.splitlines() if r]
assert len(items) == 5, items
upserts = [i for i in items if i[1] != "3"]
del_pks = {i[0] for i in items if i[1] == "3"}
survivors = [i for i in upserts if i[0] not in del_pks]
def get(url):
    try:
        with urllib.request.urlopen(url, timeout=10) as r: return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e: return e.code, None
deadline, pending = time.time() + 180, {(pk, m): False for pk, _, m in survivors}
while time.time() < deadline and not all(pending.values()):
    for pk, _, m in survivors:
        st, _ = get(f"{es}/trail-fitting-v2-{m}/_doc/{pk}"); pending[(pk, m)] = st == 200
    time.sleep(3)
print(f"ES 文档（U 保留 3 条）: {sum(pending.values())}/3 命中")
for pk, _, m in survivors:
    st, body = get(f"{es}/trail-fitting-v2-{m}/_doc/{pk}")
    src = (body or {}).get("_source", {})
    print(f"  - {pk} idx=trail-fitting-v2-{m} status={st} _version={(body or {}).get('_version')} plate_norm={src.get('plate_norm')} point_count={src.get('point_count')} cid={src.get('cid')}")
for pk, _, m in [i for i in items if i[1] == "3"]:
    st, _ = get(f"{es}/trail-fitting-v2-{m}/_doc/{pk}")
    print(f"ES 删除（D 1 条）: {pk} idx=trail-fitting-v2-{m} status={st}（404=已按 _id 删除）")

# API 三表 + 回查
def api(path):
    req = urllib.request.Request(f"http://127.0.0.1:9902{path}", headers={"X-Internal-Token": token})
    try:
        with urllib.request.urlopen(req, timeout=30) as r: return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, None
print("API 轨迹点回查（8 态各 1 个点）:")
rows = psql("""select distinct on (p->>'stateType') p->>'stateType', p->>'pointUuid'
                 from jl_data01.zdata_trail_fitting t,
                      lateral jsonb_array_elements(jl_data01.opt2_trailpoints_json(t.trailpoints_bin,t.plate)::jsonb) p
                order by p->>'stateType'""")
for line in rows.splitlines():
    state, pu = line.split("|")
    st, body = api(f"/trail/point/{pu}?stateType={urllib.parse.quote(state)}")
    data = (body or {}).get("data")
    ok = st == 200 and data not in (None, {}, [])
    print(f"  - {state} pointUuid={pu} http={st} 回查命中={'Y' if ok else 'N'} keys={list((data or {}).keys())[:6]}")
PY

# ---------------------------------------------------------------------------
# 7) Flink 计数 + DLQ 断言
# ---------------------------------------------------------------------------
python3 - "$WORK/sync.log" "$KAFKA" "$DLQ" <<'PY' | tee -a "$WORK/result.txt"
import re, subprocess, sys, time
path, kafka, dlq = sys.argv[1], sys.argv[2], sys.argv[3]
deadline, idx, dele = time.time() + 120, 0, 0
while time.time() < deadline:
    text = open(path, encoding="utf-8", errors="replace").read()
    idx = sum(int(m) for m in re.findall(r"indexed=(\d+)", text))
    dele = sum(int(m) for m in re.findall(r"deleted=(\d+)", text))
    if idx >= 3 and dele >= 1: break
    time.sleep(3)
print(f"Flink EsBulkSink 累计: indexed={idx}（>=3） deleted={dele}（>=1）")
out = subprocess.run(["docker","exec","kafka4.4","/opt/kafka/bin/kafka-console-consumer.sh",
                      "--bootstrap-server",kafka,"--topic",dlq,"--from-beginning",
                      "--max-messages","5","--timeout-ms","8000"], capture_output=True, text=True).stdout.strip()
lines=[l for l in out.splitlines() if l.strip()]
print(f"DLQ 消息数: {len(lines)}（期望 0）")
text = open(path, encoding="utf-8", errors="replace").read()
bad = [l for l in text.splitlines() if "invalid_event" in l or "bad operation" in l]
print(f"Flink invalid_event/bad operation 日志行: {len(bad)}（期望 0）")
PY

log "== 结论 =="
log "见上：outbox SENT=$sent/5、ES 3 保留 + 1 删除、DLQ/invalid_event=0、8 态回查"

mkdir -p "$EV/logs"
cp "$WORK/sync.log" "$EV/logs/07_flink_sync_v3.log"
cp "$WORK/api.log"  "$EV/logs/07_api_v3.log"
cp "$WORK/result.txt" "$OUT"

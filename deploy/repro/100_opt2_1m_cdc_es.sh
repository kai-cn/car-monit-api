#!/usr/bin/env bash
# ============================================================================
# opt2 三表 100 万：PG 变更捕获（Debezium pgoutput + Trail Outbox）→ Kafka
#                  → ES 全量回填 / 对账 / 实时同步
#
# 前置：99_opt2_1m_three_tables.sh 已完成（三表各 100 万 + 索引重建）
# 关键设计：
#   - snapshot / feerecords：Debezium pgoutput 监听 search_sync_v2_pub；
#   - trail_fitting：Outbox-only（变更同事务写 search_sync_outbox，relay 发 Kafka）；
#   - ES 侧：v2 模板 + 月索引 + *-read 别名（ToolCli es-admin）；
#   - 实时：Flink SearchSyncJob（Kafka 3 topics → ES bulk，external_gte 版本）。
# 证据：docs/flink/evidence/20261228-opt2-1m-3tables
# ============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLINK_ROOT="$REPO_ROOT/car-monit-flink"
EV="${OUT_DIR:-$REPO_ROOT/docs/flink/evidence/20261228-opt2-1m-3tables}"
PG_HOST="${PG_HOST:-127.0.0.1}"
PG_PORT="${PG_PORT:-5433}"
PG_USER="${PG_USER:-postgres}"
PG_PASS="${PG_PASS:-pg-test-2026}"
PG_DB="${PG_DB:-traffic}"
SCHEMA="${SCHEMA:-jl_data01}"
KAFKA="${KAFKA_BOOTSTRAP:-127.0.0.1:9092}"
ES="${ES:-http://127.0.0.1:9200}"
JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21}"
JAVA="$JAVA_HOME/bin/java"
TOOLS_JAR="$FLINK_ROOT/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
CDC_JAR="$FLINK_ROOT/flink-trail-cdc/target/flink-trail-cdc-1.0.0.jar"
SYNC_JAR="$FLINK_ROOT/flink-trail-search-sync/target/flink-trail-search-sync-1.0.0.jar"
SIM_JAR="$FLINK_ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
FROM_DATE="$(date -d '-91 days' +%F)"
TO_DATE="$(date -d '+1 day' +%F)"
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH" PGPASSWORD="$PG_PASS"

mkdir -p "$EV/logs" "$EV/scripts" /tmp/cdc-1m
cp "$REPO_ROOT"/deploy/repro/100_opt2_1m_cdc_es.sh "$EV/scripts/" 2>/dev/null || true
PSQL=(psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DB" -v ON_ERROR_STOP=1)

echo "== 1. CDC 前置：publication / slot / replica identity =="
if [ "${RESUME:-0}" = "1" ]; then
  # 断点续跑：CDC 与 ES bootstrap 已在上一轮完成（日志见 10-*/11-*/12-*/13-*）
  echo "[RESUME] 跳过 1~4 步：CDC 与 ES 模板沿用上一轮结果"
  ps -ef | grep -E 'flink-trail-cdc.*(mode=cdc|mode=outbox)' | grep -v grep | sed 's/  */ /g' \
    | tee "$EV/logs/10b-cdc-running-resume.log"
else
"${PSQL[@]}" -f "$FLINK_ROOT/deploy/sql/04-cdc-v2.sql" \
  > "$EV/logs/10-cdc-prepare.log" 2>&1
"${PSQL[@]}" -c "select slot_name, plugin, wal_status, restart_lsn, confirmed_flush_lsn from pg_replication_slots;" \
  -c "select pubname, puballtables from pg_publication;" \
  -c "select c.relname, c.relreplident from pg_class c join pg_namespace n on n.oid=c.relnamespace
      where n.nspname='$SCHEMA' and c.relname in
      ('ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01','zdata_trail_fitting');" \
  | tee "$EV/logs/10-cdc-state.log"

echo "== 2. 启动 CDC 采集（Debezium pgoutput） =="
nohup "$JAVA" -Xmx2g -jar "$CDC_JAR" --mode=cdc \
  --bootstrap-servers="$KAFKA" \
  --jdbc-url="jdbc:postgresql://$PG_HOST:$PG_PORT/$PG_DB" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema="$SCHEMA" \
  --slot=car_monit_search_sync_v2 --publication=search_sync_v2_pub \
  --offset-file=/tmp/cdc-1m/offsets.dat --metrics-port=18081 \
  > "$EV/logs/11-cdc-capture.log" 2>&1 &
echo $! > /tmp/cdc-1m/capture.pid
sleep 12
grep -E "运行模式|指标|Started|snapshot|事务" "$EV/logs/11-cdc-capture.log" | tail -6 | tee "$EV/logs/11-cdc-started.log"

echo "== 3. 启动 Trail Outbox Relay =="
nohup "$JAVA" -Xmx1g -jar "$CDC_JAR" --mode=outbox \
  --bootstrap-servers="$KAFKA" \
  --jdbc-url="jdbc:postgresql://$PG_HOST:$PG_PORT/$PG_DB" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema="$SCHEMA" --batch=200 \
  --metrics-port=18082 \
  > "$EV/logs/12-outbox-relay.log" 2>&1 &
echo $! > /tmp/cdc-1m/relay.pid
sleep 6
tail -3 "$EV/logs/12-outbox-relay.log" | tee "$EV/logs/12-outbox-started.log"

echo "== 4. ES 模板 + 月索引（覆盖数据窗口 $FROM_DATE ~ $TO_DATE） =="
"$JAVA" -Xmx1g -jar "$TOOLS_JAR" es-admin \
  --es="$ES" --templates="$FLINK_ROOT/deploy/es" --months=16 \
  > "$EV/logs/13-es-admin.log" 2>&1
tail -6 "$EV/logs/13-es-admin.log"
curl -s "$ES/_cat/indices/*v2*?h=index,docs.count,store.size&s=index"
fi

echo "== 5. 三表全量回填 ES（各 100 万） =="
for tbl in snapshot fee trail; do
  if [ "${RESUME:-0}" = "1" ] && grep -q '回灌完成' "$EV/logs/14-es-backfill-$tbl.log" 2>/dev/null; then
    echo "[RESUME] 跳过 $tbl：$(grep '回灌完成' "$EV/logs/14-es-backfill-$tbl.log" | tail -1)"
    continue
  fi
  # trail 首末点时间已改为 Java 侧 TrailPointBinaryCodec.decodeAny 解码
  # （SQL 函数 opt2_trailpoints_json 是 plpgsql 逐点解码，实测 2.7ms/行；
  #   Java 解码后 100 万行 74s 完成，对比见 logs/14-es-backfill-trail-elapsed.txt）。
  # 仍按 30 天分批：只是为了限制单批 JDBC fetch 的内存与 sort 规模。
  chunk_days=90
  if [ "$tbl" = "trail" ]; then chunk_days="${TRAIL_CHUNK_DAYS:-30}"; fi
  "$JAVA" -Xmx2g -jar "$TOOLS_JAR" es-backfill \
    --es="$ES" --jdbc-url="jdbc:postgresql://$PG_HOST:$PG_PORT/$PG_DB" \
    --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema="$SCHEMA" \
    --table="$tbl" --from="$FROM_DATE" --to="$TO_DATE" --chunk-days="$chunk_days" --batch=1000 \
    --error-file="$EV/logs/es-backfill-errors.ndjson" \
    > "$EV/logs/14-es-backfill-$tbl.log" 2>&1
  grep "回灌完成" "$EV/logs/14-es-backfill-$tbl.log" | tail -1
done
sleep 8
curl -s "$ES/_cat/indices/*v2*?h=index,docs.count,store.size&s=index" | tee "$EV/logs/14-es-counts.log"

echo "== 6. DB ↔ ES 数量对账 =="
for tbl in snapshot fee trail; do
  "$JAVA" -Xmx1g -jar "$TOOLS_JAR" consistency \
    --mode=count --table="$tbl" --from="$FROM_DATE" --to="$TO_DATE" --es="$ES" \
    --jdbc-url="jdbc:postgresql://$PG_HOST:$PG_PORT/$PG_DB" \
    --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema="$SCHEMA" \
    > "$EV/logs/15-consistency-$tbl.log" 2>&1 || true
  echo "[$tbl] $(tail -1 "$EV/logs/15-consistency-$tbl.log")"
done | tee "$EV/logs/15-consistency-summary.log"

echo "== 7. 变更注入（3 表，全部落在近 7 天热区） =="
"$JAVA" -Xmx1g -jar "$SIM_JAR" mutate \
  --mode=mutate --opt2=true --allow-mutations=true \
  --jdbc-url="jdbc:postgresql://$PG_HOST:$PG_PORT/$PG_DB" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema="$SCHEMA" \
  --tables=gantry,fee,trail --total=90 --rate=30 --batch=10 --hot-days=7 --seed=20261228 \
  > "$EV/logs/16-mutation.log" 2>&1
tail -4 "$EV/logs/16-mutation.log"
"${PSQL[@]}" -c "select table_name, op, count(*) from $SCHEMA.sim_change_log
  where created_at > now() - interval '10 minutes' group by 1,2 order by 1,2;" \
  | tee "$EV/logs/16-mutation-summary.log"

echo "== 8. Kafka 三 topic 位点（变更是否被捕获） =="
sleep 5
for t in search-sync-v2-flow search-sync-v2-fee search-sync-v2-trail; do
  echo "--- $t"
  docker exec kafka4.4 /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server 127.0.0.1:9092 \
    --topic "$t" --time -1 2>/dev/null || echo "topic 不存在"
done | tee "$EV/logs/17-kafka-offsets.log"
"${PSQL[@]}" -c "select (select code from $SCHEMA.opt2_code_map where domain='outbox_status' and raw_value='PENDING') as pending_code,
  status, count(*) from $SCHEMA.search_sync_outbox group by 1,2;" \
  | tee "$EV/logs/17-outbox-status.log"

echo "== 9. Flink 实时同步作业（Kafka → ES），持续 70s =="
# 传 --jdbc-url 启用整行回查（2a4662e3 的修复）：CDC 事件只带变更列，
# 直接用事件拼文档会缺 plate_norm/payfee/gantryid 等查询字段。
# 注意：sync 模块把 Flink 运行时依赖标为 provided，`-jar` 启动会
#   NoClassDefFoundError: org/apache/flink/api/common/serialization/DeserializationSchema，
# 所以用 -cp 把 tools fat jar（内含 Flink 运行时）排在后面补类。
timeout 70 "$JAVA" -Xmx1g -cp "$SYNC_JAR:$TOOLS_JAR" com.ruoyi.flink.sync.SearchSyncJob \
  --bootstrap-servers "$KAFKA" \
  --topics search-sync-v2-flow,search-sync-v2-fee,search-sync-v2-trail \
  --group search-sync-es-verify-1m --es "$ES" --sink-parallelism 1 \
  --jdbc-url="jdbc:postgresql://$PG_HOST:$PG_PORT/$PG_DB" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema="$SCHEMA" \
  > "$EV/logs/18-search-sync-job.log" 2>&1 || true
grep -E "checkpoint flush|es-bulk-sink|Job|ERROR" "$EV/logs/18-search-sync-job.log" | tail -8 | tee "$EV/logs/18-search-sync-tail.log"

echo "== 10. 实时同步结果核验（变更主键在 ES 中是否存在/已删除） =="
"${PSQL[@]}" -At -F'|' -c "select table_name, pk, op from $SCHEMA.sim_change_log
  where created_at > now() - interval '10 minutes' order by id desc limit 12;" \
  > "$EV/logs/19-mutated-keys.txt"
cat "$EV/logs/19-mutated-keys.txt"
: > "$EV/logs/19-es-verify.txt"
while IFS='|' read -r tbl pk op; do
  case "$tbl" in
    ods_rt_szdn_snapshot_flow_addcode) idx='snapshot-flow-v2-*'; key='big_id' ;;
    ods_lwzxsfsj_fee_records_01)       idx='fee-records-v2-*';   key='big_id' ;;
    zdata_trail_fitting)               idx='trail-fitting-v2-*'; key='cid' ;;
    *) continue ;;
  esac
  body="{\"size\":1,\"query\":{\"term\":{\"$key\":\"$pk\"}}}"
  cnt=$(curl -s -X POST "$ES/$idx/_search" -H 'Content-Type: application/json' -d "$body" | grep -o '"total":{"value":[0-9]*' | head -1 | grep -o '[0-9]*$')
  echo "$tbl pk=$pk op=$op es_hits=${cnt:-?}" >> "$EV/logs/19-es-verify.txt"
done < "$EV/logs/19-mutated-keys.txt"
cat "$EV/logs/19-es-verify.txt"

echo "== 11. 变更后再次对账 =="
for tbl in snapshot fee trail; do
  "$JAVA" -Xmx1g -jar "$TOOLS_JAR" consistency \
    --mode=count --table="$tbl" --from="$FROM_DATE" --to="$TO_DATE" --es="$ES" \
    --jdbc-url="jdbc:postgresql://$PG_HOST:$PG_PORT/$PG_DB" \
    --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema="$SCHEMA" \
    > "$EV/logs/20-consistency-after-$tbl.log" 2>&1 || true
  echo "[$tbl] $(tail -1 "$EV/logs/20-consistency-after-$tbl.log")"
done | tee "$EV/logs/20-consistency-after.log"

echo "[100_opt2_1m_cdc_es] done, evidence=$EV"
echo "CDC/Relay 仍在后台运行：pid=$(cat /tmp/cdc-1m/capture.pid)/$(cat /tmp/cdc-1m/relay.pid)"

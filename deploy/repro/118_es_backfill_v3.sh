#!/usr/bin/env bash
# ============================================================================
# 新 schema 三表 ES 全量回填（v3 验收库，10 万级）
#
# 为什么是「删索引再重建」而不是 delete_by_query：
#   3. delete_by_query 会把每个文档的 internal version +1 并留下 tombstone；
#      回填默认用 version=0 + external_gte，遇到墓碑就恒 409（日志里表现为
#      skipped(已存在)=全部行，但 _count=0）。重建索引可同时清掉墓碑与版本号。
# 步骤：删 202609~202612 三族索引 → es-admin 重建（模板+别名）→ 三表回填 → 计数断言
# 用法：bash deploy/repro/118_es_backfill_v3.sh
# ============================================================================
set -uo pipefail
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
ES="http://127.0.0.1:9200"
ROOT="${ROOT:-/mnt/d/work/IdeaProjects/car-monit-api}"
EV="$ROOT/docs/flink/evidence/20261229-v3-schema-e2e"
LOG="$EV/logs/14_es_backfill_v3.log"
JAVA="/usr/lib/jvm/java-21/bin/java"
TOOLS_JAR="$ROOT/car-monit-flink/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
SYNC_JAR="$ROOT/car-monit-flink/flink-trail-search-sync/target/flink-trail-search-sync-1.0.0.jar"
mkdir -p "$EV/logs" "$EV/results"
: > "$LOG"

echo "== 三表 ES 回填（v3 验收库）$(date -Iseconds) ==" | tee -a "$LOG"

echo "-- 1) 删除 202609~202612 三族索引（重建以清除墓碑版本）" | tee -a "$LOG"
for fam in snapshot-flow fee-records trail-fitting; do
  for m in 202609 202610 202611 202612; do
    idx="$fam-v2-$m"
    code=$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "$ES/$idx")
    echo "  删除 $idx -> $code（404=本来不存在）" | tee -a "$LOG"
  done
done

echo "-- 2) es-admin 重建索引与别名（近 4 个月）" | tee -a "$LOG"
"$JAVA" -Xmx1g -cp "$TOOLS_JAR:$SYNC_JAR" com.ruoyi.flink.tools.ToolCli es-admin \
  --es "$ES" --months=4 --templates="$ROOT/car-monit-flink/deploy/es" >>"$LOG" 2>&1
echo "exit=$?" | tee -a "$LOG"

echo "-- 3) 三表回填" | tee -a "$LOG"
for t in snapshot fee trail; do
  "$JAVA" -Xmx2g -cp "$TOOLS_JAR:$SYNC_JAR" com.ruoyi.flink.tools.ToolCli es-backfill \
    --es "$ES" --jdbc-url="jdbc:postgresql://127.0.0.1:${PGPORT:-5433}/traffic" \
    --jdbc-user="${PGUSER:-postgres}" --jdbc-password="$PGPASSWORD" \
    --schema=jl_data01 --table="$t" \
    --from=2026-09-01 --to=2026-12-29 --batch=1000 >>"$LOG" 2>&1
  echo "  $t exit=$? $(grep -o '回灌完成：rows=[0-9]* errors=[0-9]* skipped(已存在)=[0-9]*' "$LOG" | tail -1)" | tee -a "$LOG"
done

sleep 5
for fam in snapshot-flow fee-records trail-fitting; do curl -s -X POST "$ES/$fam-v2-*/_refresh" >/dev/null; done
echo "-- 4) ES 计数 vs PG 计数" | tee -a "$LOG"
ES_CNT=$(curl -s "$ES/_cat/indices?h=index,docs.count" | grep -E "v2-2026(09|10|11|12)" | sort)
echo "$ES_CNT" | tee -a "$LOG"
PG_CNT=$(psql "$PG" -At -F'|' -c "select 'trail', count(*) from jl_data01.zdata_trail_fitting
  union all select 'snapshot', count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode
  union all select 'fee', count(*) from jl_data01.ods_lwzxsfsj_fee_records_01")
echo "$PG_CNT" | tee -a "$LOG"
for fam in trail-fitting snapshot-flow fee-records; do
  sum=$(echo "$ES_CNT" | grep "$fam-v2" | awk '{s+=$2} END {print s+0}')
  echo "  $fam: ES=$sum" | tee -a "$LOG"
done

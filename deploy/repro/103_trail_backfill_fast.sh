#!/usr/bin/env bash
# trail 回填优化后的干净复跑：删索引 → 重建 → 计时回填 100 万
set -uo pipefail
REPO=/mnt/d/work/IdeaProjects/car-monit-api
EV=$REPO/docs/flink/evidence/20261228-opt2-1m-3tables
ES=http://127.0.0.1:9200
JAVA=/usr/lib/jvm/java-21/bin/java
TOOLS=$REPO/car-monit-flink/flink-trail-tools/target/flink-trail-tools-1.0.0.jar

echo "== 删除旧 trail v2 索引（清掉上一轮 486k 的部分结果） =="
# es9 默认 action.destructive_requires_name=true，通配删索引会被 400 拒绝，必须逐个点名删
for n in $(curl -s "$ES/_cat/indices/trail-fitting-v2-*?h=index&s=index"); do
  echo -n "$n "; curl -s -X DELETE "$ES/$n"; echo
done
sleep 3

echo "== 用 es-admin 重建月索引与 read 别名 =="
"$JAVA" -Xmx1g -jar "$TOOLS" es-admin --es="$ES" --templates="$REPO/car-monit-flink/deploy/es" --months=16 \
  > "$EV/logs/15-es-admin-trail-recreate.log" 2>&1
tail -3 "$EV/logs/15-es-admin-trail-recreate.log"
curl -s "$ES/_cat/indices/trail-fitting-v2-*?h=index,docs.count&s=index" | tr '\n' ' '; echo

echo "== 全量回填 100 万（Java 解码首末点时间） =="
FROM_DATE=$(date -d '-91 days' +%F)
TO_DATE=$(date -d '+1 day' +%F)
START=$(date +%s)
"$JAVA" -Xmx2g -jar "$TOOLS" es-backfill \
  --es="$ES" --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic \
  --jdbc-user=postgres --jdbc-password=pg-test-2026 --schema=jl_data01 \
  --table=trail --from="$FROM_DATE" --to="$TO_DATE" --chunk-days=90 --batch=1000 \
  --error-file="$EV/logs/es-backfill-errors.ndjson" \
  > "$EV/logs/14-es-backfill-trail.log" 2>&1
END=$(date +%s)
echo "elapsed_seconds=$((END-START))" | tee "$EV/logs/14-es-backfill-trail-elapsed.txt"
grep '回灌完成' "$EV/logs/14-es-backfill-trail.log" | tail -1 | tee -a "$EV/logs/14-es-backfill-trail-elapsed.txt"
curl -s "$ES/trail-fitting-v2-read/_count" | tee -a "$EV/logs/14-es-backfill-trail-elapsed.txt"; echo
curl -s "$ES/_cat/indices/trail-fitting-v2-2026*?h=index,docs.count,store.size&s=index" | tee -a "$EV/logs/14-es-backfill-trail-elapsed.txt"

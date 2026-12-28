#!/usr/bin/env bash
# 复现：CDC→ES 文档完整性验证 / 整行回查修复 / 全天回填 / ES vs PG 多条件模糊查询对比
# 说明：本脚本按本轮实测命令整理，供复核执行；执行 mutation 会真实修改 fee 表（3 行）。
set -uo pipefail
EV=/workspace/evidence/20261228-cdc-es-complete
API=/workspace/car-monit-api
FLINK=$API/car-monit-flink
JDBC='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01'
API_ENV_COMMON=(
  "SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_URL=${JDBC}&stringtype=unspecified&options=-c%20statement_timeout%3D30000"
  "SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_USERNAME=postgres"
  "SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_PASSWORD=pg-test-2026"
  "TRAFFIC_INTERNAL_TOKEN=cmt-internal-token-2026-opt2"
  "SUSPICIOUS_SYNC_SECRET=cmt-suspicious-secret-2026-opt2"
  "SYSBASE_URL=http://127.0.0.1:9989"
)

# 0) 容器（已存在则 start）
# docker start cmt-pg18 redis-single redis-cluster-7000 redis-cluster-7001 redis-cluster-7002 cmt-kafka cmt-es

# 1) 双 API：9902=ES 引擎，9903=legacy(PG)
start_api() { # $1=port $2=engine $3=log
  (cd "$API" && exec env JAVA_HOME=/opt/jdks/jdk21 PATH=/opt/jdks/jdk21/bin:$PATH \
    "${API_ENV_COMMON[@]}" "TRAFFIC_QUERY_ENGINE=$2" \
    /opt/jdks/jdk21/bin/java -Xms512m -Xmx1536m -jar pro-business-api/target/pro-business-api-1.0.jar --server.port="$1" \
    >>"$3" 2>&1)
}
# start_api 9902 es   "$EV/logs/api-es.log" &
# start_api 9903 legacy "$EV/logs/api-pg.log" &

# 2) CDC 采集（需 /tmp/cdc.cp 含 kafka-clients-3.6.1 与 flink-trail-cdc 依赖）
# java -cp "$(cat /tmp/cdc.cp)" com.ruoyi.flink.cdc.CdcCaptureMain \
#   --mode cdc --bootstrap-servers 127.0.0.1:9092 \
#   --jdbc-url "$JDBC" --jdbc-user postgres --jdbc-password pg-test-2026 --schema jl_data01 \
#   --slot car_monit_search_sync_v2 --publication search_sync_v2_pub \
#   --offset-file /tmp/cdc-offsets.dat >>"$EV/logs/cdc-capture.log" 2>&1 &

# 3) SearchSyncJob（带 jdbc 参数开启整行回查；/tmp/sync.cp 末尾需含 flink-connector-base）
# java -cp "$(cat /tmp/sync.cp)" com.ruoyi.flink.sync.SearchSyncJob \
#   --bootstrap-servers 127.0.0.1:9092 --topics search-sync-v2-fee --group search-sync-hydrate-20261228 \
#   --es http://127.0.0.1:9200 --sink-parallelism 4 \
#   --jdbc-url "$JDBC" --jdbc-user postgres --jdbc-password pg-test-2026 --schema jl_data01 \
#   >>"$EV/logs/search-sync-job.log" 2>&1 &

# 4) PG 真实变更（UPDATE/INSERT/DELETE），记录变更前后快照
# /usr/bin/python3 "$EV/scripts/do_fee_mutation2.py" > "$EV/logs/fee-mutation2.json"

# 5) 校验 ES 文档字段（变更行完整字段；旧文档缺失计数）
# curl -s 'http://127.0.0.1:9200/fee-records-v2-read/_search?q=big_id:(990000000000000001%20OR%20990000000000000002)&size=5&pretty'
# curl -s -H 'Content-Type: application/json' 'http://127.0.0.1:9200/fee-records-v2-202511/_count' \
#   -d '{"query":{"bool":{"must_not":[{"exists":{"field":"plate_norm"}}]}}}'

# 6) 回填 2025-11-30 全天（修复后工具含 plate_color）
# java -cp "$(cat /tmp/tools.cp)" com.ruoyi.flink.tools.EsBackfillCli \
#   --from=2025-11-30 --to=2025-12-01 --table=fee --limit=0 \
#   --es http://127.0.0.1:9200 --jdbc-url "$JDBC" --jdbc-user postgres --jdbc-password pg-test-2026 \
#   --schema jl_data01 --error-file "$EV/logs/backfill-errors-day.ndjson" \
#   >>"$EV/logs/es-backfill-day.log" 2>&1

# 7) ES vs PG 查询对比（需 9902/9903 就绪）
/usr/bin/python3 "$EV/scripts/query_compare_all.py" | tee "$EV/query-compare/api-compare-ext.txt"

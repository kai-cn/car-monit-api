#!/usr/bin/env bash
# 对抗性独立审核（2026-12-08）修复复验证据：route_* 查询可达性 + 覆盖率。
# 可复算：在 PG/Kafka/ES 容器运行、routechk2 已灌 e2e 数据的环境下重跑本脚本。
# 用法：bash docs/flink/evidence/2026-12-08/verify_route_query.sh
set -euo pipefail

PG="docker exec car-monit-pg psql -U gaussdb -d routechk2 -tA"
ES="http://localhost:9200"

echo "== 1. DB 侧：route_* 按 cid 去重的覆盖率（修复后 203 条完整行程）=="
$PG -F '|' -c "WITH t AS (SELECT payload::jsonb p FROM jl_data01.search_sync_outbox_v2 WHERE table_name='zdata_trail_fitting') \
SELECT count(DISTINCT p->>'cid'), \
 count(DISTINCT p->>'cid') FILTER (WHERE jsonb_array_length(coalesce(p->'route_sections','[]'::jsonb))>0), \
 count(DISTINCT p->>'cid') FILTER (WHERE jsonb_array_length(coalesce(p->'route_roads','[]'::jsonb))>0), \
 count(DISTINCT p->>'cid') FILTER (WHERE jsonb_array_length(coalesce(p->'route_orgs','[]'::jsonb))>0), \
 count(DISTINCT p->>'cid') FILTER (WHERE jsonb_array_length(coalesce(p->'route_gantries','[]'::jsonb))>0) FROM t;"
# 期望：203|203|203|203|203（trails|sections|roads|orgs|gantries）

echo "== 2. 老逻辑索引 trail_fitting 不可达（404），v2 读别名可达（200）=="
curl -s -o /dev/null -w "trail_fitting -> HTTP %{http_code}\n" "$ES/trail_fitting"
curl -s -o /dev/null -w "trail-fitting-v2-read -> HTTP %{http_code}\n" "$ES/trail-fitting-v2-read"

echo "== 3. v2 读别名 route_* wildcard 命中（模拟 UnifiedQueryService TRAIL 查询）=="
ROUTE=$($PG -c "select payload::jsonb->'route_sections'->>0 from jl_data01.search_sync_outbox_v2 where table_name='zdata_trail_fitting' and jsonb_array_length(payload::jsonb->'route_sections')>0 limit 1;" | head -1)
curl -s -X GET "$ES/trail-fitting-v2-read/_search" -H 'Content-Type: application/json' \
  -d "{\"size\":1,\"query\":{\"wildcard\":{\"route_sections\":\"*${ROUTE}*\"}}}" \
  | python3 -c "import json,sys;d=json.load(sys.stdin);print('route_sections ~ *${ROUTE}* hits =',d['hits']['total']['value'])"
echo "提示：tollname 的 entollstationname/extollstationname 在 v2/v3 模板 index:false，"
echo "      ES 路径已跳过并告警；按收费站过滤走 MySQL 降级路径（真实物理列 like）。"

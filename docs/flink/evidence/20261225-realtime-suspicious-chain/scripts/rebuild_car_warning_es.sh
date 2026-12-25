#!/usr/bin/env bash
# 重建 car-warning 索引（确保 car-warning-template 先写入）并回灌全量预警数据
set -euo pipefail
bash /mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-realtime-suspicious-chain/scripts/wsl_deploy_api_only.sh

TOKEN=$(python3 - <<'EOF'
for line in open('/srv/env/wsl-prod.env'):
    if line.startswith('TRAFFIC_INTERNAL_TOKEN='):
        print(line.strip().split('=', 1)[1]); break
EOF
)

echo "== ES before =="
curl -s "http://127.0.0.1:9200/car-warning/_count"; echo

# 删除旧动态映射索引（car-warning 为纯 ES 展示索引，数据可由 PG 回灌恢复）
curl -s -X DELETE "http://127.0.0.1:9200/car-warning" ; echo

echo "== bootstrap (with ensureCarWarningTemplate) =="
curl -s -X POST -H "X-Internal-Token: $TOKEN" "http://127.0.0.1:9902/api/v3/es/car-warning/bootstrap"; echo

echo "== mapping check =="
curl -s "http://127.0.0.1:9200/car-warning/_mapping" | python3 -c "
import sys,json
d=json.load(sys.stdin)['car-warning']['mappings']
print('dynamic:', d.get('dynamic'))
p=d['properties']
print('id:', p['id'], 'car_no:', p['car_no'], 'gantry_time:', p['gantry_time'])
"

echo "== backfill full (bare yyyy-MM-dd startTime + DESC limit) =="
curl -s -X POST -H "X-Internal-Token: $TOKEN" \
  "http://127.0.0.1:9902/api/v3/sync/car-warning/backfill?startTime=2025-10-01&endTime=2026-12-26%2000:00:00&limit=10000"; echo

curl -s -X POST "http://127.0.0.1:9200/car-warning/_refresh" >/dev/null
echo "== ES after refresh =="
curl -s "http://127.0.0.1:9200/car-warning/_count"; echo

echo "== API warning/list direct =="
curl -s -H "X-Internal-Token: $TOKEN" "http://127.0.0.1:9902/api/v1/bigscreen/warning/list?limit=100" \
  | python3 -c "
import sys,json
rows=json.load(sys.stdin)
print('type:', type(rows).__name__, 'len:', len(rows) if rows is not None else None)
if rows: print('first:', json.dumps({k:rows[0].get(k) for k in ('carNo','plateColor','gantryTime','gantrytStation')}, ensure_ascii=False))
"

echo "== API warning/list by carNo=浙FFBN8N =="
curl -s -G -H "X-Internal-Token: $TOKEN" --data-urlencode "carNo=浙FFBN8N" --data "limit=100" \
  "http://127.0.0.1:9902/api/v1/bigscreen/warning/list" \
  | python3 -c "
import sys,json
rows=json.load(sys.stdin)
print('len:', len(rows) if rows is not None else None, [r.get('carNo') for r in (rows or [])][:10])
"

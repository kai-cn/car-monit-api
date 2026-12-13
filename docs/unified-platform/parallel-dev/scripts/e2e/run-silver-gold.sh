#!/usr/bin/env bash
# T-09/T-13 实跑：在 Flink 写出的真实 Bronze 数据上跑 Silver 与 Gold。
#   ./run-silver-gold.sh 2026-12-13
set -u
source /workspace/e2e/keys.env
cd /workspace/repo/car-monit-lakehouse

export LAKEHOUSE_ENV=dev
export LAKEHOUSE_CATALOG_TYPE=rest
export LAKEHOUSE_CATALOG_URI=http://127.0.0.1:8181
export LAKEHOUSE_WAREHOUSE=s3://lake/warehouse
export LAKEHOUSE_CATALOG_PROPERTIES="{\"s3.endpoint\":\"http://127.0.0.1:9000\",\"s3.path-style-access\":\"true\",\"s3.access-key-id\":\"lakeadmin\",\"s3.secret-access-key\":\"lakeadmin123\",\"client.region\":\"us-east-1\"}"
export LAKEHOUSE_PAYLOAD_MODE=aesgcm
export LAKEHOUSE_AES_KEYS="{\"v1\":\"hex:$AES\"}"
export LAKEHOUSE_AES_ACTIVE_KEY=v1
export LAKEHOUSE_PLATE_HMAC_KEYS="{\"v1\":\"hex:$PLATE\"}"
export LAKEHOUSE_PLATE_HMAC_ACTIVE_KEY=v1
export PYTHONPATH=src

DAY="${1:-$(date -u +%Y-%m-%d)}"

echo "===== [1/3] bootstrap：建 Silver/Gold 表 ====="
python3 -m lakehouse.cli bootstrap 2>&1 | tail -5

echo "===== [2/3] silver --date $DAY ====="
/usr/bin/time -f "silver 耗时 %e s，峰值内存 %M KB" \
  python3 -m lakehouse.cli silver --date "$DAY" --out "/workspace/e2e/evidence/silver-$DAY.json" 2>&1 | tail -12

echo "===== [3/3] gold --date $DAY ====="
/usr/bin/time -f "gold 耗时 %e s，峰值内存 %M KB" \
  python3 -m lakehouse.cli gold --date "$DAY" --out "/workspace/e2e/evidence/gold-$DAY.json" 2>&1 | tail -12

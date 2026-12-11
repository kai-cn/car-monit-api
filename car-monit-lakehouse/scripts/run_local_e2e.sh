#!/usr/bin/env bash
# 端到端自检：不依赖 Kafka/MinIO，用本地 sqlite catalog + JSONL 回放跑通
# bootstrap → sample → ingest → reconcile → 维护计划 → API。
#
#   ./scripts/run_local_e2e.sh
#
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
WORK="${WORK:-/tmp/lakehouse-e2e}"
rm -rf "$WORK"
mkdir -p "$WORK"

export PYTHONPATH="$ROOT/src"
export LAKEHOUSE_ENV=dev
export LAKEHOUSE_CATALOG_TYPE=sql
export LAKEHOUSE_CATALOG_URI="sqlite:///$WORK/catalog.db"
export LAKEHOUSE_WAREHOUSE="file://$WORK/warehouse"
export LAKEHOUSE_PAYLOAD_MODE=gzip
export LAKEHOUSE_PLATE_HMAC_KEYS='{"v1":"hex:0f0e0d0c0b0a09080706050403020100"}'
export LAKEHOUSE_PLATE_HMAC_ACTIVE_KEY=v1
export LAKEHOUSE_API_TOKEN=local-dev-token-0123456789abcdef0123456789abcdef
export LAKEHOUSE_DLQ_PATH="$WORK/dlq.jsonl"
export LAKEHOUSE_STATE_DIR="$WORK/state"
export LAKEHOUSE_FLUSH_ROWS=50
export LAKEHOUSE_LOG_FORMAT=text
export LAKEHOUSE_LOG_LEVEL=WARNING

step() { printf '\n\033[1m== %s ==\033[0m\n' "$1"; }

step "bootstrap"
python3 -m lakehouse.cli bootstrap | head -20

step "sample"
python3 -m lakehouse.cli sample --out "$WORK/sample.jsonl" --per-source 3

step "ingest（首次）"
python3 -m lakehouse.cli ingest --replay "$WORK/sample.jsonl" --idle-timeout 1

step "ingest（重放同一位点，应全部标重复）"
python3 -m lakehouse.cli ingest --replay "$WORK/sample.jsonl" --seek-earliest --idle-timeout 1

step "reconcile"
python3 -m lakehouse.cli reconcile --start 2026-12-11 --end 2026-12-11

step "maintain --plan-compaction"
python3 -m lakehouse.cli maintain --plan-compaction | head -25

step "serve + 探活"
python3 -m lakehouse.cli serve &
SERVER_PID=$!
trap 'kill $SERVER_PID 2>/dev/null || true' EXIT
sleep 4
curl -fsS "http://127.0.0.1:${LAKEHOUSE_API_PORT:-8080}/healthz"; echo
curl -fsS "http://127.0.0.1:${LAKEHOUSE_API_PORT:-8080}/readyz"; echo
curl -fsS -H "X-Internal-Token: $LAKEHOUSE_API_TOKEN" \
  "http://127.0.0.1:${LAKEHOUSE_API_PORT:-8080}/v1/status" | head -c 400; echo
curl -fsS "http://127.0.0.1:${LAKEHOUSE_API_PORT:-8080}/metrics" | grep -c '^lakehouse_' | xargs echo "指标条数:"

printf '\n\033[32m端到端自检通过\033[0m  工作目录：%s\n' "$WORK"

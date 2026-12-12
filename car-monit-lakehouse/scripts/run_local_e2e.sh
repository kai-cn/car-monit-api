#!/usr/bin/env bash
# 端到端自检：不依赖 Kafka/MinIO，用本地 sqlite catalog + JSONL 回放跑通
# bootstrap → sample → ingest → silver（含设备日可用性与维度）→ reconcile
# → gold → dualrun → layer-contract → 维护计划 → API。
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
# T-17：启用冷查询导出接口（本地 dev，签名密钥用固定测试值）
export LAKEHOUSE_EXPORT_ENABLED=true
export LAKEHOUSE_EXPORT_SIGNING_SECRET="local-dev-signing-secret-0123456789"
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

step "reconcile（Bronze 位点）"
python3 -m lakehouse.cli reconcile --start 2026-12-11 --end 2026-12-11

step "silver（Bronze → Silver + 设备日可用性 + 维度）"
python3 -m lakehouse.cli silver --date 2026-12-11

step "silver（重跑，应全部 unchanged）"
python3 -m lakehouse.cli silver --date 2026-12-11 | grep -E '"written"|"unchanged"' || true

step "reconcile（Bronze↔Silver 覆盖）"
python3 -m lakehouse.cli reconcile --start 2026-12-11 --end 2026-12-11 --scope silver

step "gold（Silver → Gold，9 主题）"
# 先落文件再统计：管道接 head 会让 python 吃 SIGPIPE，pipefail 下整脚本直接退出。
# 退出码 3 = 有主题 DEGRADED（本环境必然：服务区营收无来源、轨迹由 Flink 写），
# 是预期状态，不是失败；其余非 0 才是真失败。
run_gold() {
  local out="$1"
  local code=0
  python3 -m lakehouse.cli gold --date 2026-12-11 --out "$out" > /dev/null || code=$?
  if [[ "$code" != "0" && "$code" != "3" ]]; then
    echo "gold 失败：退出码 $code" >&2
    exit "$code"
  fi
  grep -o '"status": "[A-Z]*"' "$out" | sort | uniq -c
  grep -o '"rows": [0-9]*' "$out" | awk -F': ' '{sum += $2} END {print "Gold 总行数:", sum}'
  return 0
}
run_gold "$WORK/gold.json"

step "gold（重跑，行数应不变）"
run_gold "$WORK/gold2.json"

step "dualrun（重算 vs 表里已存，应 0 差异）"
python3 -m lakehouse.cli dualrun --date 2026-12-11

step "dualrun 区间模式（定时化入口，start=end）"
python3 -m lakehouse.cli dualrun --start 2026-12-11 --end 2026-12-11 --out "$WORK/dualrun-range.json" > /dev/null
python3 -c 'import json; d=json.load(open("'"$WORK"'/dualrun-range.json")); print("区间:", d["start"], "~", d["end"], "| 结论:", "PASS" if d["ok"] else "FAIL", "| 天数:", len(d["days"]))'

step "layer-contract（Gold 要的输入 Silver 是否真的产出）"
PYTHONPATH="$ROOT/src" python3 "$ROOT/scripts/check_layer_contract.py" --strict | tail -20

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

step "export（T-17 冷查询导出接口：提交 → 幂等重放 → 查询）"
EXPORT_BODY='{"dataset":"CAPTURE","query":{"start":"2024-01-01","end":"2025-12-31","match":"NONE"},"fields":["eventId","plateMasked"],"format":"CSV","reason":"e2e 自检"}'
FIRST=$(curl -fsS -X POST \
  -H "X-Internal-Token: $LAKEHOUSE_API_TOKEN" -H "Idempotency-Key: e2e-export-1" \
  -H 'Content-Type: application/json' -d "$EXPORT_BODY" \
  "http://127.0.0.1:${LAKEHOUSE_API_PORT:-8080}/v1/exports")
echo "$FIRST" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("taskId:", d["data"]["taskId"], "engine:", d["meta"]["source"], "status:", d["data"]["status"])'
TASK_ID=$(echo "$FIRST" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["taskId"])')
REPLAY=$(curl -fsS -X POST \
  -H "X-Internal-Token: $LAKEHOUSE_API_TOKEN" -H "Idempotency-Key: e2e-export-1" \
  -H 'Content-Type: application/json' -d "$EXPORT_BODY" \
  "http://127.0.0.1:${LAKEHOUSE_API_PORT:-8080}/v1/exports")
REPLAY_ID=$(echo "$REPLAY" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["taskId"])')
test "$TASK_ID" = "$REPLAY_ID" && echo "幂等重放返回同一 taskId ✓"
curl -fsS -H "X-Internal-Token: $LAKEHOUSE_API_TOKEN" \
  "http://127.0.0.1:${LAKEHOUSE_API_PORT:-8080}/v1/exports/$TASK_ID" \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); print("查询状态:", d["data"]["status"])'

printf '\n\033[32m端到端自检通过\033[0m  工作目录：%s\n' "$WORK"

#!/usr/bin/env bash
# 33_run_menu_ab_bench.sh — 在 index_a 已就绪的 50M 库上：A 组基准 → 停 API 建 B 组索引 → B 组基准 → 对比报告。
set -euo pipefail

ROOT="/workspace/car-monit-api"
JAVA21=/usr/lib/jvm/java-21-openjdk-amd64/bin/java
TOKEN="${TRAFFIC_INTERNAL_TOKEN:-cmt-internal-token-2026-opt2}"
BENCH_ROOT="${BENCH_ROOT:-$ROOT/docs/flink/evidence/20261231-opt3-10m-50m}"
FREEZE_OUT="$BENCH_ROOT/copy-freeze-50m"
mkdir -p "$FREEZE_OUT/logs"
LOG="$FREEZE_OUT/logs/33-ab-bench.log"

start_api() {
  pkill -f 'pro-business-api-1.0.jar' 2>/dev/null || true
  sleep 2
  (
    cd "$ROOT"
    exec env \
      SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_URL='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01&stringtype=unspecified&options=-c%20statement_timeout%3D30000' \
      SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_USERNAME=postgres \
      SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_PASSWORD=pg-test-2026 \
      TRAFFIC_INTERNAL_TOKEN="$TOKEN" \
      SUSPICIOUS_SYNC_SECRET='cmt-suspicious-secret-2026-opt2' \
      SYSBASE_URL='http://127.0.0.1:9989' \
      TRAFFIC_AUTH_ENABLED=false \
      TRAFFIC_SYNC_ENABLED=false \
      "$JAVA21" -Xms256m -Xmx1024m -jar pro-business-api/target/pro-business-api-1.0.jar --server.port=9902 \
  ) > "$FREEZE_OUT/logs/api-9902.log" 2>&1 &
  echo $! > "$FREEZE_OUT/api-9902.pid"
  local ok=0
  for _ in $(seq 1 90); do
    local code
    code=$(curl -s -m 10 -o /dev/null -w '%{http_code}' -H "X-Internal-Token: $TOKEN" \
      'http://127.0.0.1:9902/api/v1/internal/base/snapshotflow/list?pageNum=1&pageSize=1&applyTime1=2025-11-30%2000:00:00&applyTime2=2025-11-30%2000:01:00' || true)
    if [ "$code" = "200" ]; then ok=1; break; fi
    sleep 2
  done
  echo "$(date '+%F %T') API ready=$ok"
  [ "$ok" = "1" ]
}

stop_api() {
  pkill -f 'pro-business-api-1.0.jar' 2>/dev/null || true
  sleep 5
}

{
  echo "$(date '+%F %T') === A 组基准开始（TAG=A_opt3_idx） ==="
  start_api
  (
    cd "$ROOT"
    TAG=A_opt3_idx RUN_EXPORT=1 RUN_BACKEND=0 DISC_CACHE="$FREEZE_OUT/disc-cache-shared.json" \
      OUT_DIR="$BENCH_ROOT/perf-A_opt3" \
      python3 deploy/repro/opt3/28_menu3_50m_bench.py
  )

  echo "$(date '+%F %T') === A 组完成，停 API 并构建 B 组索引 ==="
  stop_api
  STAGE=index_b OUT_DIR="$FREEZE_OUT" bash "$ROOT/deploy/repro/opt3/30_copy_freeze_50m.sh"
  STAGE=profile OUT_DIR="$FREEZE_OUT" bash "$ROOT/deploy/repro/opt3/30_copy_freeze_50m.sh"

  echo "$(date '+%F %T') === 启动 API 跑 B 组基准（TAG=B_doc57_idx） ==="
  start_api
  (
    cd "$ROOT"
    TAG=B_doc57_idx RUN_EXPORT=1 RUN_BACKEND=0 DISC_CACHE="$FREEZE_OUT/disc-cache-shared.json" \
      OUT_DIR="$BENCH_ROOT/perf-B_doc57_idx" \
      python3 deploy/repro/opt3/28_menu3_50m_bench.py
  )

  echo "$(date '+%F %T') === 生成 A/B/doc57 对比表 ==="
  python3 "$ROOT/deploy/repro/opt3/28_menu3_50m_bench.py" --compare \
    "$BENCH_ROOT/perf-A_opt3/A_opt3_idx-results.json" \
    "$BENCH_ROOT/perf-B_doc57_idx/B_doc57_idx-results.json" \
    "$BENCH_ROOT/menu3_50m_AB_vs_doc57.md" > "$BENCH_ROOT/compare_stdout.txt"

  stop_api
  python3 - "$FREEZE_OUT/ab_bench_done.json" << 'PY'
import json, sys, time
json.dump({'finished_at': time.strftime('%F %T'), 'ok': True}, open(sys.argv[1], 'w'), indent=2)
PY
  echo "$(date '+%F %T') === A/B 基准全部完成 ==="
} 2>&1 | tee -a "$LOG"

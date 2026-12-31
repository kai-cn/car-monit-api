#!/usr/bin/env bash
# 32_stage_b_to_indexa_chain.sh — 守候 10M 质量抽检完成后，串行执行 50M precheck→smoke→load→index_a→profile。
set -euo pipefail

ROOT="/workspace/car-monit-api"
EVID="$ROOT/docs/flink/evidence/20261230-opt3/logs"
DONE_Q="$EVID/20_trail_10m_quality_done.json"
export OUT_DIR="${OUT_DIR:-$ROOT/docs/flink/evidence/20261231-opt3-10m-50m/copy-freeze-50m}"
mkdir -p "$OUT_DIR/logs"
LOG="$OUT_DIR/logs/32-chain.log"

{
  echo "$(date '+%F %T') waiting for $DONE_Q"
  while [ ! -f "$DONE_Q" ]; do
    sleep 20
  done

  python3 -c "import json; d=json.load(open('$DONE_Q')); assert d.get('verifier_rc')==0 and d.get('sampled_rows',0)>=20000, d"

  echo "$(date '+%F %T') 10M quality verified; starting 50M stage chain"
  stages=(precheck smoke load index_a profile)
  if [ -f "$OUT_DIR/load_started.flag" ] && [ -f "$OUT_DIR/smoke_summary.json" ]; then
    wl=$(PGPASSWORD=pg-test-2026 psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -At -c 'show wal_level')
    spass=$(python3 -c "import json; print(json.load(open('$OUT_DIR/smoke_summary.json')).get('pass'))")
    if [ "$wl" = "minimal" ] && [ "$spass" = "True" ]; then
      echo "$(date '+%F %T') 检测到 load_started.flag 且 wal_level=minimal、smoke pass=True，跳过 precheck/smoke 断点续跑 load"
      stages=(load index_a profile)
    fi
  fi
  for st in "${stages[@]}"; do
    echo "=== STAGE=$st $(date '+%F %T') ==="
    STAGE="$st" OUT_DIR="$OUT_DIR" bash "$ROOT/deploy/repro/opt3/30_copy_freeze_50m.sh"
  done

  python3 - "$OUT_DIR/stage_a_chain_done.json" << 'PY'
import json, sys, time
json.dump({'finished_at': time.strftime('%F %T'),
           'stages': ['precheck', 'smoke', 'load', 'index_a', 'profile'], 'ok': True},
          open(sys.argv[1], 'w'), indent=2)
PY
  echo "$(date '+%F %T') chain finished through index_a"
} 2>&1 | tee -a "$LOG"

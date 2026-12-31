#!/usr/bin/env bash
# 36_bench_then_restore_chain.sh — 守候 50M A 组装载链完成后，无人值守串行执行：
#   33（A/B 三菜单基准 + B 组索引 + doc57 对比）→ 34（恢复 PG logical/复制槽/索引/ES/CDC/SearchSync/Outbox/三端）
#   → 22（CDC→ES CRUD 实测）+ 35（Outbox→Kafka→SearchSync→ES 实测）→ final_chain_done.json。
# 任一主阶段失败即中断并保留现场，不写成功标记。
set -uo pipefail

ROOT="/workspace/car-monit-api"
FREEZE_OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261231-opt3-10m-50m/copy-freeze-50m}"
PROD_DIR="$ROOT/docs/flink/evidence/20261231-opt3-10m-50m/prod-restore"
mkdir -p "$FREEZE_OUT/logs" "$PROD_DIR/logs"
LOG="$FREEZE_OUT/logs/36-bench-restore-chain.log"

exec > >(tee -a "$LOG") 2>&1
echo "$(date '+%F %T') [36] waiting for $FREEZE_OUT/stage_a_chain_done.json"

t0=$(date +%s)
while [ ! -f "$FREEZE_OUT/stage_a_chain_done.json" ]; do
  sleep 30
  now=$(date +%s)
  if [ $((now - t0)) -gt 86400 ]; then
    echo "$(date '+%F %T') [36] 等待超过 24h，退出"
    exit 1
  fi
done

echo "$(date '+%F %T') [36] A 组装载链完成标记已出现，核验 smoke/load 结果"
python3 - "$FREEZE_OUT" << 'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(f'{p}/smoke_summary.json'))
l = json.load(open(f'{p}/load_summary.json'))
c = json.load(open(f'{p}/stage_a_chain_done.json'))
assert s.get('pass') is True, s
assert l.get('pass') is True, l
assert c.get('ok') is True, c
print('precheck/load verified:', l)
PY
if [ $? -ne 0 ]; then
  echo "$(date '+%F %T') [36] ERROR: smoke/load 行数未达标，中止后续 bench/restore，保留现场"
  exit 2
fi

echo "$(date '+%F %T') [36] === 启动 33 A/B 三菜单基准 ==="
bash "$ROOT/deploy/repro/opt3/33_run_menu_ab_bench.sh"
rc33=$?
echo "$(date '+%F %T') [36] 33 退出 rc=$rc33"
if [ $rc33 -ne 0 ] || [ ! -f "$FREEZE_OUT/ab_bench_done.json" ]; then
  python3 - "$PROD_DIR/final_chain_failed.json" "$rc33" << 'PY'
import json, sys, time
json.dump({'failed_stage': '33_menu_ab_bench', 'rc': int(sys.argv[2]), 'at': time.strftime('%F %T')},
          open(sys.argv[1], 'w'), indent=2)
PY
  exit $rc33
fi

echo "$(date '+%F %T') [36] === 启动 34 生产配置与全链路恢复 ==="
python3 "$ROOT/deploy/repro/opt3/34_restore_prod_final.py" --stage all
rc34=$?
echo "$(date '+%F %T') [36] 34 退出 rc=$rc34"
if [ $rc34 -ne 0 ]; then
  python3 - "$PROD_DIR/final_chain_failed.json" "$rc34" << 'PY'
import json, sys, time
json.dump({'failed_stage': '34_restore_prod', 'rc': int(sys.argv[2]), 'at': time.strftime('%F %T')},
          open(sys.argv[1], 'w'), indent=2)
PY
  exit $rc34
fi

echo "$(date '+%F %T') [36] === 增量实测：22 CDC→ES 与 35 Outbox→ES ==="
CDC_ES_OUT="$PROD_DIR/37_cdc_es_crud_prod.json" python3 "$ROOT/deploy/repro/opt3/22_cdc_es_crud.py"
rc22=$?
OUTBOX_ES_OUT="$PROD_DIR/36_outbox_es_verify.json" python3 "$ROOT/deploy/repro/opt3/35_outbox_es_verify.py"
rc35=$?

python3 - "$PROD_DIR/final_chain_done.json" "$rc22" "$rc35" << 'PY'
import json, sys, time
r22, r35 = int(sys.argv[2]), int(sys.argv[3])
d = {'finished_at': time.strftime('%F %T'), 'rc_33': 0, 'rc_34': 0, 'rc_22_cdc_es': r22, 'rc_35_outbox_es': r35,
     'all_ok': (r22 == 0 and r35 == 0)}
json.dump(d, open(sys.argv[1], 'w'), ensure_ascii=False, indent=2)
print('final_chain_done:', d)
PY

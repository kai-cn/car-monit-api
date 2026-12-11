#!/usr/bin/env bash
# 一键复现全部验证，并把结果写入 evidence/*.txt。
#
#   ./scripts/verify_all.sh
#
# 覆盖：服务单测 → 规范门禁 → 吞吐基线 → 本地端到端。
# 全程离线，不依赖 Kafka/MinIO/Spark；总耗时约 30 秒。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SVC="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$SVC/.." && pwd)"
EVIDENCE="$SVC/evidence"
mkdir -p "$EVIDENCE"

echo "===== [1/4] 服务全量测试 ====="
cd "$SVC"
PYTHONPATH=src python3 -m pytest tests/ --override-ini addopts= -q 2>&1 | tee "$EVIDENCE/pytest.txt"

echo "===== [2/4] 规范门禁 ====="
cd "$REPO_ROOT"
{
  echo "===== spec_lint ====="
  python3 tools/unified-platform/spec_lint.py
  echo "SPEC_LINT_EXIT=$?"
  echo "===== toolchain tests ====="
  python3 -m pytest tools/unified-platform/tests/test_toolchain.py --override-ini addopts= -q
  echo "TOOLCHAIN_EXIT=$?"
  echo "===== gen_contracts --check ====="
  python3 tools/unified-platform/gen_contracts.py --check
  echo "GEN_CONTRACTS_EXIT=$?"
} 2>&1 | tee "$EVIDENCE/gates.txt"
grep -q "SPEC_LINT_EXIT=0" "$EVIDENCE/gates.txt"
grep -q "TOOLCHAIN_EXIT=0" "$EVIDENCE/gates.txt"
grep -q "GEN_CONTRACTS_EXIT=0" "$EVIDENCE/gates.txt"

echo "===== [3/4] 吞吐基线 ====="
cd "$SVC"
PYTHONPATH=src:scripts python3 scripts/bench.py --events 20000 --batch 20000 2>&1 | tee "$EVIDENCE/bench.txt"

echo "===== [4/4] 本地端到端 ====="
timeout 240 "$SCRIPT_DIR/run_local_e2e.sh" 2>&1 | tee "$EVIDENCE/e2e.txt"

echo "全部验证通过；证据见 $EVIDENCE"

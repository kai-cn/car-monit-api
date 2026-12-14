#!/usr/bin/env bash
# 全部门禁，一次跑完并把输出落到 evidence/。
# 第三轮（2026-12-12）基线：lakehouse 542 passed（第二轮 220）。
#
# 为什么"不 fail-fast"：三条线互不依赖，一处红就退出会让人以为其余两条也红，
# 于是重跑、再重跑。这里全部跑完，最后统一汇总，红的那条单独看。
#
# 用法：
#   docs/unified-platform/parallel-dev/verify_round.sh            # 全跑
#   SKIP_JAVA=1 docs/unified-platform/parallel-dev/verify_round.sh  # 只跑 Python 侧
#
# 依赖：python3（3.11+）、mvn（可选，JDK 21）。全离线，不需要 Kafka/MinIO。

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
OUT="$ROOT/docs/unified-platform/parallel-dev/evidence"
mkdir -p "$OUT"

export PYTEST_DISABLE_PLUGIN_AUTOLOAD=1
export PYTHONPATH="$ROOT/car-monit-lakehouse/src${PYTHONPATH:+:$PYTHONPATH}"

declare -a NAMES=()
declare -a CODES=()

run() {
  local name="$1"
  local log="$2"
  shift 2
  printf '>>> %-22s ' "$name"
  if "$@" >"$log" 2>&1; then
    printf 'PASS  (%s)\n' "${log#"$ROOT"/}"
    CODES+=("0")
  else
    printf 'FAIL  (%s)\n' "${log#"$ROOT"/}"
    CODES+=("1")
  fi
  NAMES+=("$name")
}

cd "$ROOT" || exit 1

# --- 湖仓线：Silver + Gold + 双跑 + 导出 API（基线 220，第三轮 542） ------------
run "lakehouse-pytest" "$OUT/pytest-lakehouse.txt" \
  python3 -m pytest car-monit-lakehouse

# --- 契约线：Java 52 例 -------------------------------------------------------
if [[ "${SKIP_JAVA:-0}" != "1" ]]; then
  run "contract-mvn" "$OUT/mvn-unified-contract.txt" \
    mvn -B -ntp -pl unified-contract test
else
  printf '>>> %-22s SKIP  (SKIP_JAVA=1)\n' "contract-mvn"
fi

# --- 契约线：Java↔Python 对拍 + 工具链 --------------------------------------
run "contract-parity" "$OUT/pytest-parity.txt" \
  python3 -m pytest tools/unified-platform/tests/test_contract_parity.py
run "tools-pytest" "$OUT/pytest-tools.txt" \
  python3 -m pytest tools/unified-platform/tests
run "spec-lint" "$OUT/spec-lint.txt" \
  python3 tools/unified-platform/spec_lint.py
# 文档口径（台账条数 / 版本头 / ADR 索引无断链）
run "doc-consistency" "$OUT/doc-consistency.txt" \
  python3 tools/unified-platform/doc_consistency.py
# 写域审计：T-11 迁写后本仓应为 **0 处** dws_* 写点（写权限属于 dws-worker）
run "write-domain" "$OUT/write-domain.txt" \
  python3 tools/unified-platform/write_domain.py
# API 无 MySQL 连接（M5-B 验收第 1 条）：代码 + 依赖 + 字典改读副本表
run "no-mysql" "$OUT/no-mysql.txt" \
  python3 tools/unified-platform/check_no_mysql.py

# --- 安全线：自检必须能红，干净仓库必须 exit 0 -------------------------------
run "secret-scan" "$OUT/secret-scan.txt" \
  bash -c 'python3 docs/security/secret_scan.py --selftest && python3 docs/security/secret_scan.py .'

# --- 层间契约：Gold 声明的输入 Silver 是否真的产出 ---------------------------
# 第三轮起用 --strict：10 处阻塞已清零，再有缺口必须红。
# "待接生产"（external/pending 生产者）只报告不阻断——那是数据供给问题，不是契约问题。
run "layer-contract" "$OUT/layer-contract.txt" \
  python3 car-monit-lakehouse/scripts/check_layer_contract.py --strict

echo
echo "================ 汇总 ================"
fail=0
for i in "${!NAMES[@]}"; do
  if [[ "${CODES[$i]}" == "0" ]]; then
    printf '  %-22s PASS\n' "${NAMES[$i]}"
  else
    printf '  %-22s FAIL\n' "${NAMES[$i]}"
    fail=1
  fi
done

if [[ "$fail" == "0" ]]; then
  echo "全部门禁 PASS；证据在 ${OUT#"$ROOT"/}/"
else
  echo "有门禁 FAIL；先看 evidence/ 里对应的 txt，不要重跑。"
fi
exit "$fail"

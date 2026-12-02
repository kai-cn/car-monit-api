#!/usr/bin/env bash
# ============================================================================
# 本地 CI（与 .github/workflows/flink-ci.yml + flink-full-link.yml 等价）
#
# 为什么需要它：
#   - GitHub Actions 的 runner 行为无法在本机完全复刻（尤其 Docker service container）；
#   - 现场/内网环境通常不能访问 GitHub，需要一个可离线执行的同一套门禁；
#   - 出问题时能逐段执行，而不是等 CI 日志。
#
# 阶段：
#   1. actionlint 校验工作流（若已安装）
#   2. mvn clean verify（单测）
#   3. e2e（内嵌真实 Kafka + PostgreSQL）
#   4. full-link（真实 Kafka + PG + Redis + Flink 集群，需 Docker）
#   5. 造数冒烟（20 万/表）
#   6. 接口压测冒烟（可选，需 --api-url）
#
# 用法：
#   ./scripts/ci-local.sh                          # 1~3 + 5
#   ./scripts/ci-local.sh --with-full-link=true    # 追加 4
#   ./scripts/ci-local.sh --api-url=http://... --api-token=xxx
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_DIR="$(cd "${MODULE_DIR}/.." && pwd)"
OUT_DIR="${MODULE_DIR}/target/ci-local"
WITH_FULL_LINK=false
API_URL=""
API_TOKEN=""
SKIP_TESTS=false

for arg in "$@"; do
  case "$arg" in
    --with-full-link=*) WITH_FULL_LINK="${arg#*=}" ;;
    --api-url=*) API_URL="${arg#*=}" ;;
    --api-token=*) API_TOKEN="${arg#*=}" ;;
    --skip-tests=*) SKIP_TESTS="${arg#*=}" ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "未知参数: $arg"; exit 2 ;;
  esac
done

mkdir -p "${OUT_DIR}"
if [[ -z "${JAVA_HOME:-}" ]]; then
  for candidate in /usr/lib/jvm/java-11-openjdk-amd64 /usr/lib/jvm/java-8-openjdk-amd64; do
    [[ -x "${candidate}/bin/java" ]] && export JAVA_HOME="${candidate}" && break
  done
fi
export PATH="${JAVA_HOME:-}/bin:${PATH}"

step() { echo -e "\n==================== $* ===================="; }
fail() { echo "FAILED: $*" | tee -a "${OUT_DIR}/summary.txt"; exit 1; }
ok() { echo "PASS: $*" | tee -a "${OUT_DIR}/summary.txt"; }

: > "${OUT_DIR}/summary.txt"

step "1/6 工作流静态校验"
if command -v actionlint >/dev/null 2>&1; then
  (cd "${REPO_DIR}" && actionlint .github/workflows/flink-ci.yml .github/workflows/flink-full-link.yml \
    .github/workflows/flink-release.yml) || fail "actionlint"
  ok "actionlint"
else
  echo "actionlint 未安装，跳过（CI 中由 GitHub 校验）" | tee -a "${OUT_DIR}/summary.txt"
fi

if [[ "${SKIP_TESTS}" != "true" ]]; then
  step "2/6 单元测试"
  (cd "${MODULE_DIR}" && mvn -B -ntp clean verify) > "${OUT_DIR}/mvn-verify.log" 2>&1 || fail "mvn verify"
  ok "单元测试（27+ 用例）"
else
  (cd "${MODULE_DIR}" && mvn -B -ntp -DskipTests install) > "${OUT_DIR}/mvn-package.log" 2>&1 || fail "mvn package"
fi

step "3/6 内嵌全链路 e2e"
(cd "${MODULE_DIR}" && java -Dfile.encoding=UTF-8 -Xmx1500m \
  -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar \
  e2e --duration=30 --rate=4 --out=target/e2e-ci) 2>&1 | tee "${OUT_DIR}/e2e.log"
grep -q '"passed":true' "${MODULE_DIR}/target/e2e-ci/verify-report.json" || fail "e2e 校验"
ok "内嵌 e2e"

if [[ "${WITH_FULL_LINK}" == "true" ]]; then
  step "4/6 真实中间件全链路"
  (cd "${MODULE_DIR}" && ./scripts/full-link-test.sh --duration=60 --rate=20 --parallelism=4 \
    --skip-build=true) 2>&1 | tee "${OUT_DIR}/full-link.log"
  grep -q '"passed":true' "${MODULE_DIR}/target/full-link/verify-report.json" || fail "full-link 校验"
  ok "真实中间件全链路"
else
  echo "跳过真实中间件全链路（--with-full-link=true 开启）" | tee -a "${OUT_DIR}/summary.txt"
fi

step "5/6 造数冒烟（20 万/表）"
(cd "${MODULE_DIR}" && java -Dfile.encoding=UTF-8 -Xmx1500m \
  -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar \
  gen-local --rows=200000 --threads=2 --seed-trails=true) 2>&1 | tee "${OUT_DIR}/gen-local.log"
grep -q "批量生成完成" "${OUT_DIR}/gen-local.log" || fail "造数冒烟"
ok "造数冒烟"

step "6/6 接口压测（可选）"
if [[ -n "${API_URL}" ]]; then
  (cd "${MODULE_DIR}" && ./scripts/api-loadtest.sh --base-url="${API_URL}" --token="${API_TOKEN}" \
    --quick=true --duration=30) 2>&1 | tee "${OUT_DIR}/loadtest.log" || fail "接口压测"
  ok "接口压测"
else
  echo "未提供 --api-url，跳过接口压测" | tee -a "${OUT_DIR}/summary.txt"
fi

echo -e "\n==== 本地 CI 完成，摘要：${OUT_DIR}/summary.txt ===="
cat "${OUT_DIR}/summary.txt"

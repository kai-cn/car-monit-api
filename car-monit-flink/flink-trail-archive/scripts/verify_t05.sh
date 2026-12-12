#!/usr/bin/env bash
# T-05 归档作业验收：编译 + 单测 + 跨语言对拍，证据落 evidence/。
#
#   ./scripts/verify_t05.sh
#
# 前置：JDK 21（-proc:full 仅 21+ 支持）；Maven 3.9+。
# 全离线，不需要 Kafka / Iceberg REST / S3。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MODULE="$(cd "$SCRIPT_DIR/.." && pwd)"
FLINK_ROOT="$(cd "$MODULE/.." && pwd)"
REPO_ROOT="$(cd "$FLINK_ROOT/.." && pwd)"
EVIDENCE="$MODULE/evidence"
mkdir -p "$EVIDENCE"

# 强制优先 JDK 21：unified-contract 用 21 编译（class file 65），
# 用 JDK 20 跑会 UnsupportedClassVersion
for candidate in /root/.sdkman/candidates/java/21.0.13.1.2-amzn \
                 /usr/lib/jvm/java-21-openjdk-amd64; do
  if [ -x "$candidate/bin/java" ]; then
    export JAVA_HOME="$candidate"
    break
  fi
done
if [ -z "${JAVA_HOME:-}" ]; then
  echo "需要 JDK 21：请设置 JAVA_HOME" >&2
  exit 2
fi
export PATH="$JAVA_HOME/bin:$PATH"
echo "JAVA_HOME=$JAVA_HOME ($("$JAVA_HOME/bin/java" -version 2>&1 | head -1))"

echo "===== [1/4] 安装根 POM 与 unified-contract ====="
cd "$REPO_ROOT"
mvn -B -ntp -N install -DskipTests -q
mvn -B -ntp -pl unified-contract install -DskipTests -q

echo "===== [2/4] 编译归档模块 ====="
mvn -B -ntp -f "$FLINK_ROOT/pom.xml" -pl flink-trail-archive -am -DskipTests compile \
  2>&1 | tee "$EVIDENCE/compile.txt" | tail -5

echo "===== [3/4] 单测 + 跨语言对拍 ====="
mvn -B -ntp -f "$FLINK_ROOT/pom.xml" -pl flink-trail-archive -am test \
  -Dtest='*Test' -DfailIfNoTests=false 2>&1 | tee "$EVIDENCE/test.txt" | tail -20

grep -q "BUILD SUCCESS" "$EVIDENCE/test.txt"

# 契约侧改动（DELETE 跳过主键推导）同时落在 Python 校验器上，
# 只跑 Java 单测证明不了两侧一致，这里把对拍门禁与湖仓基座一起跑。
echo "===== [4/4] Python 侧门禁：契约对拍 + 湖仓基座 ====="
python3 -m pytest tools/unified-platform/tests -q 2>&1 \
  | tee "$EVIDENCE/python-gate.txt" | tail -3
PYTHONPATH=car-monit-lakehouse/src python3 -m pytest car-monit-lakehouse/tests -q -p no:warnings 2>&1 \
  | tee "$EVIDENCE/python-lakehouse.txt" | tail -3

echo "T-05 验收通过；证据见 $EVIDENCE"

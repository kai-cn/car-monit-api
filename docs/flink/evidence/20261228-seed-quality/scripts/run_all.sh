#!/usr/bin/env bash
# 复现全部证据：克隆 schema → 修复前基线 → 修复后造数 → 质量对照 → 标识分析 → 雪花/存储/版本实测
# 前置：PG 5433 可用，jl_data01 有 legacy 原表与 dim_*；simulator jar 已按当前工作区代码构建。
set -euo pipefail
cd "$(dirname "$0")/.."
DSN="postgresql://postgres:pg-test-2026@127.0.0.1:5433/traffic"

echo "[1/7] 克隆 jl_seedcheck"
psql "$DSN" -v ON_ERROR_STOP=1 -f scripts/01_clone_seedcheck.sql > logs/01_clone_seedcheck.log 2>&1

echo "[2/7] 修复前基线（工作区回退到 HEAD 的模拟器改动）"
cd /workspace/car-monit-api
if ! git diff --quiet -- car-monit-flink/flink-trail-simulator; then
  echo "工作区有未提交的模拟器改动；run_all.sh 需要从干净工作区开始（先 commit 或 stash）" >&2
  exit 1
fi
git checkout -- \
  car-monit-flink/flink-trail-simulator/src/main/java/com/ruoyi/flink/simulator/network/DbRoadNetworkLoader.java \
  car-monit-flink/flink-trail-simulator/src/main/java/com/ruoyi/flink/simulator/gen/EventFactory.java \
  car-monit-flink/flink-trail-simulator/src/main/java/com/ruoyi/flink/simulator/gen/VehicleProfile.java \
  car-monit-flink/flink-trail-simulator/src/main/java/com/ruoyi/flink/simulator/bulk/BulkDataGenerator.java
(cd car-monit-flink && env JAVA_HOME=/opt/jdks/jdk21 mvn -o -q -pl flink-trail-simulator -am package -DskipTests)
bash docs/flink/evidence/20261228-seed-quality/scripts/02_generate_all.sh \
  "$PWD/docs/flink/evidence/20261228-seed-quality/logs/02_generate_all_before.log"
OUT_SUFFIX=_before python3 docs/flink/evidence/20261228-seed-quality/scripts/04_quality_compare.py

echo "[3/7] 恢复修复补丁并重新构建"
git apply docs/flink/evidence/20261228-seed-quality/results/seed-quality-fix.patch
(cd car-monit-flink && env JAVA_HOME=/opt/jdks/jdk21 mvn -o -q -pl flink-trail-simulator -am package -DskipTests)

echo "[4/7] 修复后造数 + 质量对照 + 缺陷清单"
bash scripts/02_generate_all.sh
python3 scripts/04_quality_compare.py
python3 scripts/05_defect_summary.py

echo "[5/7] 标识分析（cid/datauuid/guid/pointUuid）"
python3 scripts/06_identifier_analysis.py

echo "[6/7] 雪花 ID / 存储 / 版本实测"
javac -proc:none -cp /workspace/car-monit-api/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar \
  -d build scripts/java/SnowflakeCidProbe.java
java -cp build:/workspace/car-monit-api/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar \
  SnowflakeCidProbe 5000000 > logs/07_snowflake_probe.log 2>&1
psql "$DSN" -f scripts/08_cid_storage_probe.sql > logs/08_cid_storage_probe.log 2>&1
psql "$DSN" -f scripts/09_trail_version_probe.sql > logs/09_trail_version_probe.log 2>&1

echo "[7/7] 取值域校验"
psql "$DSN" -f scripts/10_value_domain_checks.sql > logs/10_value_domain_checks.log 2>&1
echo "全部证据已生成：results/ 与 logs/"

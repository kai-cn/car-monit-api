#!/usr/bin/env bash
# 运行全部实测脚本并把日志落到证据目录（需先执行 01_rebuild_db.sh + 10_start_services.sh）。
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
API_ROOT="$(cd "$HERE/../.." && pwd)"
BACKEND_ROOT="${BACKEND_ROOT:-/workspace/car-monit-backend}"
OUT="${OUT_DIR:-$API_ROOT/docs/flink/evidence/20261225-opt2-fen-e2e}"
mkdir -p "$OUT/logs" "$OUT/screenshots"
export OUT_DIR="$OUT"

echo "[1/4] API 内部端点实测"
python3 "$HERE/20_verify_api_internal.py" 2>&1 | tee "$OUT/logs/api-internal-verify.log"
r1=${PIPESTATUS[0]}

echo "[2/4] backend 实测"
python3 "$HERE/21_verify_backend.py" 2>&1 | tee "$OUT/logs/backend-verify.log"
r2=${PIPESTATUS[0]}

echo "[3/4] frontend 浏览器实测"
python3 "$HERE/30_verify_frontend.py" 2>&1 | tee "$OUT/logs/frontend-verify.log"
r3=${PIPESTATUS[0]}

echo "[4/4] backend 雪花 ID 单元测试"
(cd "$BACKEND_ROOT" && JAVA_HOME=/opt/jdks/jdk8 PATH=/opt/jdks/jdk8/bin:$PATH \
  mvn -q -pl ruoyi-common -Dtest=SnowflakeIdGeneratorTest test) >"$OUT/logs/snowflake-unit-test.log" 2>&1
r4=$?

echo "RESULT api=$r1 backend=$r2 frontend=$r3 snowflake_test=$r4"
[ "$r1" = "0" ] && [ "$r2" = "0" ] && [ "$r3" = "0" ] && [ "$r4" = "0" ]

#!/usr/bin/env bash
# 构建并启动 api(9902) / backend(9989) / front(8080) 三个服务，日志写入 $LOG_DIR。
# 用法：LOG_DIR=/path/to/logs bash 10_start_services.sh [--skip-build]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
API_ROOT="$(cd "$HERE/../.." && pwd)"
BACKEND_ROOT="${BACKEND_ROOT:-/workspace/car-monit-backend}"
FRONT_ROOT="${FRONT_ROOT:-/workspace/car-monit-front-new}"
LOG_DIR="${LOG_DIR:-/tmp/opt2-e2e-logs}"
SKIP_BUILD="${1:-}"
mkdir -p "$LOG_DIR"

if [ "$SKIP_BUILD" != "--skip-build" ]; then
  echo "[build] api (JDK21)"
  (cd "$API_ROOT" && JAVA_HOME=/opt/jdks/jdk21 PATH=/opt/jdks/jdk21/bin:$PATH \
     mvn -q -pl pro-business-api -am -DskipTests package) >"$LOG_DIR/build_api.log" 2>&1
  echo "[build] backend (JDK8, 跳过测试编译：TrafficApiAuthLinkTest 使用 Java9+ Map.of，为既有问题)"
  (cd "$BACKEND_ROOT" && JAVA_HOME=/opt/jdks/jdk8 PATH=/opt/jdks/jdk8/bin:$PATH \
     mvn -q -pl ruoyi-admin -am -Dmaven.test.skip=true package) >"$LOG_DIR/build_backend.log" 2>&1
fi

echo "[start] api :9902"
(cd "$API_ROOT" && \
  JAVA_HOME=/opt/jdks/jdk21 PATH=/opt/jdks/jdk21/bin:$PATH \
  # options 注入 statement_timeout=30s：与 backend 导出读超时对齐，防止客户端放弃后 PG 孤儿查询长期占用 4 核
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_URL='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01&stringtype=unspecified&options=-c%20statement_timeout%3D30000' \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_USERNAME=postgres \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_PASSWORD=pg-test-2026 \
  TRAFFIC_INTERNAL_TOKEN='cmt-internal-token-2026-opt2' \
  SUSPICIOUS_SYNC_SECRET='cmt-suspicious-secret-2026-opt2' \
  SYSBASE_URL='http://127.0.0.1:9989' \
  TRAFFIC_AUTH_ENABLED="${TRAFFIC_AUTH_ENABLED:-false}" \
  nohup /opt/jdks/jdk21/bin/java -Xms512m -Xmx${API_XMX:-1536m} -jar pro-business-api/target/pro-business-api-1.0.jar --server.port=9902 \
  >"$LOG_DIR/api_run.log" 2>&1 & echo $! >"$LOG_DIR/api.pid")

echo "[start] backend :9989"
(cd "$BACKEND_ROOT" && \
  JAVA_HOME=/opt/jdks/jdk8 PATH=/opt/jdks/jdk8/bin:$PATH \
  SPRING_DATASOURCE_DRUID_MASTER_USERNAME=postgres \
  SPRING_DATASOURCE_DRUID_MASTER_PASSWORD=pg-test-2026 \
  JWT_SECRET='cmt-jwt-secret-2026-opt2-0123456789abcdef' \
  VEHICLE_MONITOR_BASE_URL='http://127.0.0.1:9902' \
  TRAFFIC_INTERNAL_TOKEN='cmt-internal-token-2026-opt2' \
  SUSPICIOUS_SYNC_SECRET='cmt-suspicious-secret-2026-opt2' \
  EXPORT_DOWNLOAD_SECRET='cmt-export-download-secret-2026-opt2-abcdef' \
  RUOYI_PROFILE='/tmp/ruoyi-upload' \
  nohup /opt/jdks/jdk8/bin/java -Xms512m -Xmx${BACKEND_XMX:-1536m} -jar ruoyi-admin/target/ruoyi-admin.jar --server.port=9989 \
  >"$LOG_DIR/backend_run.log" 2>&1 & echo $! >"$LOG_DIR/backend.pid")

echo "[start] front :8080 (node14 dev server, 代理 /dev-api -> 127.0.0.1:9989)"
(cd "$FRONT_ROOT" && \
  PATH=/opt/node14/bin:$PATH BROWSER=none VUE_APP_PROXY_TARGET='http://127.0.0.1:9989' NODE_OPTIONS="--max-old-space-size=${FRONT_MAX_OLD_SPACE:-3072}" \
  nohup ./node_modules/.bin/vue-cli-service serve --port 8080 \
  >"$LOG_DIR/front_run.log" 2>&1 & echo $! >"$LOG_DIR/front.pid")

echo "[wait] api / backend / front"
for i in $(seq 1 60); do
  # 健康检查必须带分页与时间窗口，并限制单次 curl 最长 10s：
  # 不带条件的 fee list 在千万/亿级表上会触发全表 Sort+Count，无超时的 curl 会挂起整轮循环。
  a=$(curl -s --max-time 10 -o /dev/null -w "%{http_code}" -H 'X-Internal-Token: cmt-internal-token-2026-opt2' 'http://127.0.0.1:9902/api/v1/internal/base/feerecords/list?pageNum=1&pageSize=1&inApplyTime1=2025-11-30%2000:00:00&inApplyTime2=2025-11-30%2000:01:00' || true)
  b=$(curl -s --max-time 10 -o /dev/null -w "%{http_code}" http://127.0.0.1:9989/captchaImage || true)
  c=$(curl -s --max-time 10 -o /dev/null -w "%{http_code}" http://127.0.0.1:8080/ || true)
  [ "$a" = "200" ] && [ "$b" = "200" ] && [ "$c" = "200" ] && break
  sleep 3
done
echo "[ready] api=$a backend=$b front=$c (logs: $LOG_DIR)"

#!/usr/bin/env bash
# 在 WSL 内执行：部署新版 API(9902)、Backend(9989) 与模拟器 jar，并按业务节拍 produce 多路段可疑行程
set -uo pipefail

API_SRC=/mnt/d/work/IdeaProjects/car-monit-api/pro-business-api/target/pro-business-api-1.0.jar
API_DST=/home/dev/IdeaProjects/car-monit-api/pro-business-api/target/pro-business-api-1.0.jar
BE_SRC=/mnt/d/work/IdeaProjects/car-monit-backend-new/ruoyi-admin/target/ruoyi-admin.jar
BE_DST=/home/dev/IdeaProjects/car-monit-backend/ruoyi-admin/target/ruoyi-admin.jar
SIM_SRC=/mnt/d/work/IdeaProjects/car-monit-api/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar
DEPLOY=/srv/car-monit/flink-deploy
SIM_DST="$DEPLOY/flink-trail-simulator-1.0.0.jar"

echo "=== 1. deploy API & Backend ==="
cp "$API_SRC" "$API_DST" || exit 11
cp "$BE_SRC" "$BE_DST" || exit 12
sudo -n systemctl restart car-monit-api.service car-monit-backend.service || exit 13

echo "=== 2. deploy simulator jar ==="
if [ ! -f "$SIM_DST.bak-before-suspicious" ]; then
  sudo -n cp "$SIM_DST" "$SIM_DST.bak-before-suspicious"
fi
sudo -n cp "$SIM_SRC" "$SIM_DST" || exit 14
sudo -n chmod 644 "$SIM_DST"

echo "=== 3. wait services up ==="
api_ok=0; be_ok=0
for i in $(seq 1 60); do
  a=$(curl -s -o /dev/null -w '%{http_code}' -m 2 http://127.0.0.1:9902/captchaImage || true)
  b=$(curl -s -o /dev/null -w '%{http_code}' -m 2 http://127.0.0.1:9989/captchaImage || true)
  # API 没有 /captchaImage 端点，返回 404 同样代表 Tomcat 已启动并可处理 HTTP
  if [ "$a" != "000" ] && [ -n "$a" ]; then api_ok=1; fi
  if [ "$b" = "200" ]; then be_ok=1; fi
  if [ "$api_ok" = "1" ] && [ "$be_ok" = "1" ]; then
    echo "both up after $((i*3))s (api=$a backend=$b)"
    break
  fi
  sleep 3
done
echo "api_ok=$api_ok be_ok=$be_ok"
if [ "$api_ok" != "1" ] || [ "$be_ok" != "1" ]; then
  systemctl is-active car-monit-api.service car-monit-backend.service
  exit 15
fi

echo "=== 4. run simulator produce with suspicious rate 0.5 ==="
START=$(date -u -d '3 hours ago' +%Y-%m-%dT%H:%M:%SZ)
export CAR_MONIT_SIM_SUSPICIOUS_RATE=0.5
START="$START" RATE=4 DURATION=150 TIME_SCALE=60 DRAIN=20 \
  bash /mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-ui-produce-trail/scripts/wsl_run_produce.sh
rc=$?
echo "produce exit rc=$rc"
exit $rc

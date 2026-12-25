#!/usr/bin/env bash
# 将 Windows 侧最新构建的 api/backend jar 部署到 WSL 并重启 systemd 服务
set -euo pipefail
API_SRC=/mnt/d/work/IdeaProjects/car-monit-api/pro-business-api/target/pro-business-api-1.0.jar
API_DST=/home/dev/IdeaProjects/car-monit-api/pro-business-api/target/pro-business-api-1.0.jar
BE_SRC=/mnt/d/work/IdeaProjects/car-monit-backend-new/ruoyi-admin/target/ruoyi-admin.jar
BE_DST=/home/dev/IdeaProjects/car-monit-backend/ruoyi-admin/target/ruoyi-admin.jar
BK=/srv/backups/20261225-chain-fix
mkdir -p "$BK"
[ -f "$API_DST" ] && cp -n "$API_DST" "$BK/pro-business-api-1.0.jar.bak" || true
[ -f "$BE_DST" ] && cp -n "$BE_DST" "$BK/ruoyi-admin.jar.bak" || true
cp "$API_SRC" "$API_DST"
cp "$BE_SRC" "$BE_DST"
echo "copied jars:"
ls -la "$API_DST" "$BE_DST"
sudo -n systemctl restart car-monit-api.service
sudo -n systemctl restart car-monit-backend.service
echo "restarted; waiting for ports..."
for i in $(seq 1 60); do
  a=$(curl -s -o /dev/null -w '%{http_code}' -m 2 http://127.0.0.1:9902/captchaImage || true)
  b=$(curl -s -o /dev/null -w '%{http_code}' -m 2 http://127.0.0.1:9989/captchaImage || true)
  if [ "$a" = "404" ] || [ "$a" = "200" ]; then
    if [ "$b" = "200" ]; then echo "services up after ${i}s (api=$a backend=$b)"; exit 0; fi
  fi
  sleep 2
done
echo "timeout waiting services: api=$a backend=$b"
exit 1

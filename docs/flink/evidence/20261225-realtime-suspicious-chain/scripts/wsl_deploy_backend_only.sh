#!/usr/bin/env bash
set -euo pipefail
BE_SRC=/mnt/d/work/IdeaProjects/car-monit-backend-new/ruoyi-admin/target/ruoyi-admin.jar
BE_DST=/home/dev/IdeaProjects/car-monit-backend/ruoyi-admin/target/ruoyi-admin.jar
cp "$BE_SRC" "$BE_DST"
sudo -n systemctl restart car-monit-backend.service
for i in $(seq 1 45); do
  b=$(curl -s -o /dev/null -w '%{http_code}' -m 2 http://127.0.0.1:9989/captchaImage || true)
  if [ "$b" = "200" ]; then echo "backend up after $((i*2))s"; exit 0; fi
  sleep 2
done
echo "backend failed to come up"
tail -30 /home/dev/IdeaProjects/car-monit-backend/runtime-logs/backend-prod.log
exit 1

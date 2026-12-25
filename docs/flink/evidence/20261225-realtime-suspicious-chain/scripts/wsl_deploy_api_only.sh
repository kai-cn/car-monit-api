#!/usr/bin/env bash
set -euo pipefail
API_SRC=/mnt/d/work/IdeaProjects/car-monit-api/pro-business-api/target/pro-business-api-1.0.jar
API_DST=/home/dev/IdeaProjects/car-monit-api/pro-business-api/target/pro-business-api-1.0.jar
cp "$API_SRC" "$API_DST"
sudo -n systemctl restart car-monit-api.service
for i in $(seq 1 45); do
  a=$(curl -s -o /dev/null -w '%{http_code}' -m 2 http://127.0.0.1:9902/base/sysutilTest/syncCurrentTrack || true)
  if [ "$a" = "200" ]; then echo "api up after $((i*2))s (and initial syncCurrentTrack done)"; exit 0; fi
  sleep 2
done
echo "api failed to come up"
exit 1

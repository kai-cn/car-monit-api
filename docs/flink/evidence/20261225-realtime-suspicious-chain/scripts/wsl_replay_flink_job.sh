#!/usr/bin/env bash
# 停旧 Flink 作业 -> 替换修复 locationCode 兜底的新 jar -> 新消费组从 earliest 回放 device-raw-data 全量消息
set -euo pipefail
DEPLOY=/srv/car-monit/flink-deploy
SCRIPTS=/mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-ui-produce-trail/scripts

echo "== baseline before replay =="
docker exec -i cmt-pg18 psql -U postgres -d traffic -tAc "select 'trail='||(select count(*) from jl_data01.zdata_trail_fitting)||' snap='||(select count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode)"
echo -n "live active keys before="; docker exec redis-single redis-cli --scan --pattern 'trail:live:plate:*:active' | wc -l

bash "$DEPLOY/wsl_stop_flink_job.sh"
[ -f "$DEPLOY/flink-trail-tools-1.0.0.jar.prev" ] || cp "$DEPLOY/flink-trail-tools-1.0.0.jar" "$DEPLOY/flink-trail-tools-1.0.0.jar.prev"
cp /mnt/d/work/IdeaProjects/car-monit-api/car-monit-flink/flink-trail-tools/target/flink-trail-tools-1.0.0.jar "$DEPLOY/flink-trail-tools-1.0.0.jar"
cp "$SCRIPTS/wsl_start_flink_job.sh" "$DEPLOY/wsl_start_flink_job.sh"
chmod +x "$DEPLOY/wsl_start_flink_job.sh"
sha256sum "$DEPLOY/flink-trail-tools-1.0.0.jar"

GROUP_ID=flink-trail-wsl-20261225-r1 bash "$DEPLOY/wsl_start_flink_job.sh"
echo "== replaying; waiting for Kafka lag to drain =="
for i in $(seq 1 45); do
  sleep 4
  lag=$(docker exec kafka4.4 /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server 127.0.0.1:9092 --describe --group flink-trail-wsl-20261225-r1 2>/dev/null | awk 'NR>2 && $6 ~ /^[0-9]+$/ {s+=$6} END {print s+0}')
  echo "t=$((i*4))s lag=$lag"
  if [ "$lag" = "0" ] && [ "$i" -ge 5 ]; then
    sleep 8
    break
  fi
done
echo "== counts after replay =="
docker exec -i cmt-pg18 psql -U postgres -d traffic -tAc "select 'trail='||(select count(*) from jl_data01.zdata_trail_fitting)||' snap='||(select count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode)"
echo -n "live active keys after="; docker exec redis-single redis-cli --scan --pattern 'trail:live:plate:*:active' | wc -l

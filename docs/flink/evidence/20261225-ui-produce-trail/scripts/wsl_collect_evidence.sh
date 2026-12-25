#!/usr/bin/env bash
# 采集 WSL 侧部署与运行态证据（只读）
set -uo pipefail
echo "== date =="; date -Is
echo "== jars =="; ls -la /srv/car-monit/flink-deploy/; sha256sum /srv/car-monit/flink-deploy/*.jar
echo "== processes =="; ps -eo pid,rss,etime,args | grep -E 'flink-trail-tools|flink-trail-simulator' | grep -v grep | cut -c1-220
echo "== memory =="; free -m | head -3
echo "== kafka topic device-raw-data offsets =="
docker exec kafka4.4 /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server 127.0.0.1:9092 --topic=device-raw-data 2>&1
echo "== kafka consumer group flink-trail-wsl-20261225 =="
docker exec kafka4.4 /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server 127.0.0.1:9092 --describe --group flink-trail-wsl-20261225 2>&1
echo "== redis live trail keys =="
echo -n "trail:live:* = "; docker exec redis-single redis-cli --scan --pattern 'trail:live:*' 2>/dev/null | wc -l
echo -n "trail:live:plate:*:active = "; docker exec redis-single redis-cli --scan --pattern 'trail:live:plate:*:active' 2>/dev/null | wc -l
echo -n "car_curent_trail:* = "; docker exec redis-single redis-cli --scan --pattern 'car_curent_trail:*' 2>/dev/null | wc -l
echo "== flink job log markers =="
grep -c 'Completed checkpoint' /srv/car-monit/flink-deploy/flink-trail-job.log | sed 's/^/completed_checkpoints=/'
grep -c '原始流水批量写入失败' /srv/car-monit/flink-deploy/flink-trail-job.log | sed 's/^/raw_batch_retry_fallback_events=/'
grep -c 'ERROR' /srv/car-monit/flink-deploy/flink-trail-job.log | sed 's/^/error_lines=/'
echo "== systemd services =="
systemctl is-active car-monit-api.service car-monit-backend.service redis-cluster-single.service 2>&1

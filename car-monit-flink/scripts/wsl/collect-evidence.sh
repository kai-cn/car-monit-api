#!/usr/bin/env bash
# @description 采集 WSL 侧 Flink 部署与运行态证据（只读）：runtime jar 在 /srv/car-monit/runtime/flink，
#              job 日志在 /srv/car-monit/logs/flink。
# @author Tencent Hunyuan Hy
# @date 2026-12-29 14:40:00
# @usage bash /srv/car-monit/runtime/flink/collect-evidence.sh
set -uo pipefail
FLINK_RUNTIME_DIR="${FLINK_RUNTIME_DIR:-/srv/car-monit/runtime/flink}"
FLINK_LOG_DIR="${FLINK_LOG_DIR:-/srv/car-monit/logs/flink}"
JOB_LOG="$FLINK_LOG_DIR/flink-trail-job.log"
echo "== date =="; date -Is
echo "== jars =="; ls -la "$FLINK_RUNTIME_DIR/"; sha256sum "$FLINK_RUNTIME_DIR"/*.jar 2>/dev/null || true
echo "== processes =="; ps -eo pid,rss,etime,args | grep -E 'flink-trail-tools|flink-trail-simulator' | grep -v grep | cut -c1-220
echo "== memory =="; free -m | head -3
echo "== kafka topic device-raw-data offsets =="
docker exec kafka4.4 /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server 127.0.0.1:9092 --topic=device-raw-data 2>&1 || true
echo "== kafka consumer group flink-trail-wsl-20261225 =="
docker exec kafka4.4 /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server 127.0.0.1:9092 --describe --group "${GROUP_ID:-flink-trail-wsl-20261225}" 2>&1 || true
echo "== redis live trail keys =="
echo -n "trail:live:* = "; docker exec redis-single redis-cli --scan --pattern 'trail:live:*' 2>/dev/null | wc -l
echo -n "trail:live:plate:*:active = "; docker exec redis-single redis-cli --scan --pattern 'trail:live:plate:*:active' 2>/dev/null | wc -l
echo -n "car_curent_trail:* = "; docker exec redis-single redis-cli --scan --pattern 'car_curent_trail:*' 2>/dev/null | wc -l
echo "== flink job log markers =="
if [ -f "$JOB_LOG" ]; then
  grep -c 'Completed checkpoint' "$JOB_LOG" | sed 's/^/completed_checkpoints=/' || true
  grep -c '原始流水批量写入失败' "$JOB_LOG" | sed 's/^/raw_batch_retry_fallback_events=/' || true
  grep -c 'ERROR' "$JOB_LOG" | sed 's/^/error_lines=/' || true
fi
echo "== systemd services (Flink is script-managed; no dedicated systemd unit) =="
systemctl is-active car-monit-api.service car-monit-backend.service redis-cluster-single.service 2>&1 || true

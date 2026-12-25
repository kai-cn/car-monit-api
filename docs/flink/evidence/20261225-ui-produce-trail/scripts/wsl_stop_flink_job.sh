#!/usr/bin/env bash
# 停止 WSL 内 Flink 轨迹作业（发送 SIGTERM，让 sink 走完 close 刷盘）
set -uo pipefail
PIDFILE=/srv/car-monit/flink-deploy/flink-trail-job.pid
if [ -f "$PIDFILE" ]; then
  PID=$(cat "$PIDFILE")
  if kill -0 "$PID" 2>/dev/null; then
    kill "$PID"
    for i in $(seq 1 30); do
      kill -0 "$PID" 2>/dev/null || { echo "stopped pid=$PID"; exit 0; }
      sleep 1
    done
    kill -9 "$PID" 2>/dev/null || true
    echo "force stopped pid=$PID"
  else
    echo "not running (stale pid=$PID)"
  fi
else
  pkill -f 'flink-trail-tools-1.0.0.jar job' && echo "stopped by pkill" || echo "not running"
fi

#!/usr/bin/env bash
# @description 环境基线检查。确认 WSL 侧具备跑通「MQTT 设备接入 + 边缘节点」的前置条件，
#              并把结果写成可直接归档的证据文件。任一硬性检查失败即以非 0 退出。
# @author workbuddy
# @date 2026-12-14
# @usage bash docs/iotda/scripts/00-env-check.sh [证据输出路径]
#
# 设计说明：
#   1) 只做「读」操作，不改环境；跑多少次结果都一样，可安全重复执行。
#   2) 硬性项（docker / 内存 / 出网）失败直接 exit 1；软性项只告警。
#   3) 所有输出同时进 stdout 和证据文件，便于人工核对与归档。
set -uo pipefail

OUT="${1:-docs/iotda/evidence/$(date +%Y%m%d)-env-check.txt}"
mkdir -p "$(dirname "$OUT")"
FAIL=0

# 同时写屏幕和文件
log() { echo "$*" | tee -a "$OUT"; }
section() { log ""; log "===== $* ====="; }

: > "$OUT"

log "环境基线检查"
log "执行时间: $(date '+%Y-%m-%d %H:%M:%S %z')"
# 注意：openEuler 最小镜像里可能没有 hostname 命令，用 uname -n 兜底
log "主机: $(uname -n 2>/dev/null || cat /proc/sys/kernel/hostname 2>/dev/null || echo unknown)"

section "1. 操作系统"
if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  log "发行版: ${PRETTY_NAME:-unknown}"
  log "内核: $(uname -r)"
  log "架构: $(uname -m)"
else
  log "WARN: 无法读取 /etc/os-release"
fi

section "2. 内存与磁盘"
MEM_TOTAL_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
MEM_AVAIL_MB=$(awk '/MemAvailable/{printf "%d", $2/1024}' /proc/meminfo)
log "内存总量: ${MEM_TOTAL_MB} MB"
log "内存可用: ${MEM_AVAIL_MB} MB"
# 边缘节点 + Kafka + Flink 本机跑，建议至少 6 GB
if (( MEM_TOTAL_MB < 6000 )); then
  log "FAIL: 内存不足 6000 MB，边缘节点 + Kafka + Flink 同机运行会吃紧"
  FAIL=1
else
  log "OK: 内存满足同机运行要求"
fi
log "磁盘:"
df -h / /opt /var 2>/dev/null | awk 'NR==1 || !seen[$6]++ {print "  " $0}' | tee -a "$OUT"

section "3. Docker"
if command -v docker >/dev/null 2>&1; then
  log "版本: $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '守护进程未响应')"
  log "运行中容器:"
  docker ps --format '  {{.Names}}  {{.Status}}' 2>/dev/null | tee -a "$OUT" || log "  (无法列出)"
else
  log "FAIL: 未安装 docker"
  FAIL=1
fi

section "4. 边缘运行时（可选，未安装不算失败）"
if systemctl list-unit-files 2>/dev/null | grep -q '^edgedaemon.service'; then
  log "edgedaemon: 已注册"
  systemctl is-active edgedaemon 2>/dev/null | sed 's/^/  当前状态: /' | tee -a "$OUT"
  for c in sys-edge-hub sys-edge-agent; do
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$c"; then
      log "  $c: Up"
    else
      log "  $c: 未运行"
    fi
  done
else
  log "edgedaemon: 未安装（如需边缘验证，见 02-edge-install.sh）"
fi

section "5. 出网能力（IoTDA 接入点）"
# 设备侧 8883 与 应用侧 5671 是两个不同域名，必须分别验证
python3 - "$OUT" <<'PY' | tee -a "$OUT"
import socket, ssl, sys
targets = [
    ("e4f7c293dc.st1.iotda-device.cn-north-4.myhuaweicloud.com", 8883, "设备侧 MQTT/TLS"),
    ("e4f7c293dc.st1.iotda-app.cn-north-4.myhuaweicloud.com",    5671, "应用侧 AMQP/TLS"),
]
fail = 0
for host, port, desc in targets:
    try:
        s = socket.create_connection((host, port), timeout=10)
    except Exception as e:
        print(f"  FAIL {desc} {host}:{port} -> {e}")
        fail = 1
        continue
    try:
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        t = ctx.wrap_socket(s, server_hostname=host)
        print(f"  OK   {desc} {host}:{port} TLS={t.version()}")
        t.close()
    except Exception as e:
        print(f"  FAIL {desc} {host}:{port} TLS 握手失败 -> {e}")
        fail = 1
        try: s.close()
        except Exception: pass
sys.exit(fail)
PY
if [[ ${PIPESTATUS[0]} -ne 0 ]]; then
  log "FAIL: 至少一个 IoTDA 接入点不可达（公司网络可能拦截 8883/5671）"
  FAIL=1
fi

section "6. 工具链"
for t in python3 curl openssl helm kubectl; do
  if command -v "$t" >/dev/null 2>&1; then
    log "  $t: $(command -v "$t")"
  else
    log "  $t: 未安装（软性，视用途而定）"
  fi
done

section "结论"
if (( FAIL == 0 )); then
  log "PASS: 环境满足验证前置条件"
else
  log "FAIL: 存在硬性检查未通过，请先修复再继续"
fi
log ""
log "证据已写入: $OUT"
exit "$FAIL"

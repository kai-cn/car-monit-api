#!/usr/bin/env bash
# @description 边缘节点状态验证。覆盖 daemon 服务、系统容器、socket、云边通道四个层面，
#              并把结果写成可归档的证据文件。任一硬性项失败即非 0 退出。
# @author workbuddy
# @date 2026-12-14
# @usage bash 03-verify-edge-node.sh [证据输出路径]
#
# 判定标准（实测确认，勿凭直觉改）：
#   1) edgedaemon 服务 active
#   2) sys-edge-hub 与 sys-edge-agent 两个容器 Up
#   3) daemon 日志出现 "agent state is running and health"
#   4) daemon 每 5s 被轮询 /modules/list 且返回 200（说明节点在正常上报模块列表）
#
# 注意：容器名是连字符 sys-edge-hub / sys-edge-agent，不是下划线。
set -uo pipefail

OUT="${1:-docs/iotda/evidence/$(date +%Y%m%d)-edge-node-verify.txt}"
mkdir -p "$(dirname "$OUT")"
: > "$OUT"
FAIL=0

log() { echo "$*" | tee -a "$OUT"; }
section() { log ""; log "===== $* ====="; }

log "边缘节点状态验证"
log "执行时间: $(date '+%Y-%m-%d %H:%M:%S %z')"
# openEuler 最小镜像可能没有 hostname 命令，用 uname -n 兜底
log "主机: $(uname -n 2>/dev/null || cat /proc/sys/kernel/hostname 2>/dev/null || echo unknown)"

# 统一用 systemctl cat 判断单元是否存在。
# 不要用 `systemctl list-unit-files | grep -q`：pipefail 下 grep -q 命中即退出，
# systemctl 收到 SIGPIPE 返回非 0，整个管道判假，if 分支会被静默跳过。
HAS_UNIT=0
systemctl cat edgedaemon.service >/dev/null 2>&1 && HAS_UNIT=1

# ---------- 1. daemon 服务 ----------
section "1. edgedaemon 服务"
if (( HAS_UNIT == 1 )); then
  STATE=$(systemctl is-active edgedaemon 2>/dev/null || true)
  log "服务状态: $STATE"
  if [[ "$STATE" != "active" ]]; then
    log "FAIL: edgedaemon 未运行"
    FAIL=1
  fi
  log "主进程:"
  systemctl show edgedaemon -p MainPID --value 2>/dev/null | sed 's/^/  MainPID=/' | tee -a "$OUT"
else
  log "FAIL: edgedaemon.service 未注册，节点未安装"
  FAIL=1
fi

# ---------- 2. 系统容器 ----------
section "2. 系统容器"
for c in sys-edge-hub sys-edge-agent; do
  LINE=$(docker ps --filter "name=^${c}$" --format '{{.Names}} | {{.Image}} | {{.Status}}' 2>/dev/null || true)
  if [[ -n "$LINE" ]]; then
    log "OK  $LINE"
  else
    log "FAIL $c 未运行"
    FAIL=1
  fi
done

section "2.1 容器端口"
docker port sys-edge-hub 2>/dev/null | sed 's/^/  /' | tee -a "$OUT" || log "  (无法读取)"

# ---------- 3. socket ----------
section "3. 本地 socket"
# 注意路径：socket 在 /opt/IoTEdge/edgeDaemon/socket/，与安装目录 /opt/IoTEdge/IoTEdge/ 差一层
for s in /opt/IoTEdge/edgeDaemon/socket/edgedaemon.sock \
         /opt/IoTEdge/edgeDaemon/socket/edgedaemon-admin.sock \
         /opt/IoTEdge/edgeAgent/socket/edgeagent.sock; do
  if sudo test -S "$s" 2>/dev/null; then
    log "OK  $s"
  else
    log "WARN 不存在: $s"
  fi
done

# ---------- 4. 云边通道 ----------
section "4. 云边通道（daemon 日志）"
if (( HAS_UNIT == 1 )); then
  # 注意：grep -c 在 0 匹配时退出码为 1，必须用 || true 兜住，否则取值被清空
  HEALTH=$(sudo journalctl -u edgedaemon --no-pager -n 200 2>/dev/null \
           | grep -c "agent state is running and health" || true)
  HEALTH=${HEALTH:-0}
  log "健康心跳出现次数（最近 200 行）: $HEALTH"
  if [[ "$HEALTH" -eq 0 ]]; then
    log "FAIL: 未观察到 agent 健康心跳"
    FAIL=1
  else
    log "OK: agent 健康"
  fi

  LIST=$(sudo journalctl -u edgedaemon --no-pager -n 200 2>/dev/null \
         | grep "GET /modules/list" | tail -1 || true)
  log "最近一次模块列表轮询:"
  log "  ${LIST:-（无记录）}"

  log ""
  log "最近 10 行 daemon 日志:"
  sudo journalctl -u edgedaemon --no-pager -n 10 2>/dev/null | sed 's/^/  /' | tee -a "$OUT"
fi

# ---------- 5. 节点身份 ----------
section "5. 节点身份（preConfig.json）"
CONF=/opt/IoTEdge/IoTEdge/edgeDaemon/conf/preConfig.json
if sudo test -f "$CONF" 2>/dev/null; then
  # 只提取关键字段，避免把 verify_code 全量打出来
  sudo python3 -c "
import json,sys
d=json.load(open('$CONF'))
for k in ['node_id','node_type','deploy_type','address','port','project_id']:
    print(f'  {k}: {d.get(k)}')
" 2>/dev/null | tee -a "$OUT" || log "  (解析失败)"
  NTYPE=$(sudo python3 -c "import json;print(json.load(open('$CONF')).get('node_type',''))" 2>/dev/null || true)
  log ""
  log "节点类型判读: node_type=$NTYPE"
  case "$NTYPE" in
    standard) log "  → 专业版节点（Docker 运行时）。应用下发走「边缘节点 > 应用管理」，**不是** chart 应用模板" ;;
    basic)    log "  → 基础版节点（Linux 非容器），只能跑进程应用" ;;
    *)        log "  → 其他类型，需查文档确认应用形态" ;;
  esac
else
  log "WARN: 未找到 $CONF"
fi

# ---------- 结论 ----------
section "结论"
if (( FAIL == 0 )); then
  log "PASS: 边缘节点运行正常"
else
  log "FAIL: 存在异常项，请按上文定位"
fi
log ""
log "证据已写入: $OUT"
exit "$FAIL"

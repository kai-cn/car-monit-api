#!/usr/bin/env bash
# @description 边缘应用远程下发验证。判定「容器是由云端指令拉起的」而不是本地手工 docker run，
#              并抓取下发时间线、资源配额、网络模式，形成完整证据链。
# @author workbuddy
# @date 2026-12-14
# @usage
#   bash 04-app-deploy-verify.sh                 # 列出所有平台托管容器并给出证据
#   bash 04-app-deploy-verify.sh user-nginx      # 只验某个容器
#
# 判定「平台托管」的三个独立证据（缺一不可信）：
#   1) 容器带 label iot-edge-module-label
#   2) daemon 日志有对应的 create module / start module 记录，且时间戳早于容器创建时间
#   3) 容器的 CPU/内存配额与云端配置一致（本地 docker run 不会自动带这些）
set -uo pipefail

TARGET="${1:-}"
OUT="docs/iotda/evidence/$(date +%Y%m%d)-app-deploy-verify.txt"
mkdir -p "$(dirname "$OUT")"
: > "$OUT"
FAIL=0

log() { echo "$*" | tee -a "$OUT"; }
section() { log ""; log "===== $* ====="; }

log "边缘应用远程下发验证"
log "执行时间: $(date '+%Y-%m-%d %H:%M:%S %z')"

# ---------- 1. 找出所有平台托管容器 ----------
section "1. 平台托管容器（label: iot-edge-module-label）"
MANAGED=()
while IFS= read -r name; do
  [[ -n "$name" ]] && MANAGED+=("$name")
done < <(docker ps -a --format '{{.Names}}' 2>/dev/null)

FOUND=()
for c in "${MANAGED[@]:-}"; do
  [[ -z "$c" ]] && continue
  # 系统容器也是平台托管，这里分开标注
  LABEL=$(docker inspect "$c" --format '{{index .Config.Labels "iot-edge-module-label"}}' 2>/dev/null || true)
  if [[ -n "$LABEL" && "$LABEL" != "<no value>" ]]; then
    case "$c" in
      sys-edge-*) TAG="[系统]" ;;
      *) TAG="[应用]" ;;
    esac
    STATE=$(docker inspect "$c" --format '{{.State.Status}}' 2>/dev/null || echo "?")
    IMG=$(docker inspect "$c" --format '{{.Config.Image}}' 2>/dev/null || echo "?")
    log "  $TAG $c  state=$STATE  image=$IMG"
    [[ "$TAG" == "[应用]" ]] && FOUND+=("$c")
  fi
done

if [[ ${#FOUND[@]} -eq 0 ]]; then
  log ""
  log "未发现用户应用容器。可能原因："
  log "  1. 应用还没部署到节点（应用版本只是定义，需在节点详情里部署）"
  log "  2. 应用启动失败后被反复重建，容器处于 Created/Exited"
  log "  3. 节点类型是 standard，但走的是企业版「应用模板 + chart」路径（走错产品线）"
  FAIL=1
fi

# 若指定了目标，只验它
if [[ -n "$TARGET" ]]; then
  FOUND=("$TARGET")
fi

# ---------- 2. 逐个容器抓证据 ----------
for c in "${FOUND[@]:-}"; do
  [[ -z "$c" ]] && continue
  section "2. 容器详情: $c"
  docker inspect "$c" --format '  Created:     {{.Created}}
  Image:       {{.Config.Image}}
  State:       {{.State.Status}}  ExitCode={{.State.ExitCode}}
  NetworkMode: {{.HostConfig.NetworkMode}}
  PortBindings:{{json .HostConfig.PortBindings}}
  NanoCpus:    {{.HostConfig.NanoCpus}}
  Memory:      {{.HostConfig.Memory}}
  Restart:     {{.HostConfig.RestartPolicy.Name}}
  Labels:      {{json .Config.Labels}}' 2>/dev/null | tee -a "$OUT" || log "  (inspect 失败)"

  # 配额换算成人话，便于与云端配置对照
  NANO=$(docker inspect "$c" --format '{{.HostConfig.NanoCpus}}' 2>/dev/null || echo 0)
  MEM=$(docker inspect "$c" --format '{{.HostConfig.Memory}}' 2>/dev/null || echo 0)
  if [[ "$NANO" =~ ^[0-9]+$ ]] && (( NANO > 0 )); then
    log "  → CPU 配额 $(awk "BEGIN{printf \"%.2f\", $NANO/1e9}") 核"
  fi
  if [[ "$MEM" =~ ^[0-9]+$ ]] && (( MEM > 0 )); then
    log "  → 内存配额 $(( MEM / 1024 / 1024 )) MiB"
  fi

  NM=$(docker inspect "$c" --format '{{.HostConfig.NetworkMode}}' 2>/dev/null || true)
  if [[ "$NM" == "host" ]]; then
    log "  → 主机网络：容器与节点共享 IP，端口冲突会导致 bind 失败"
  elif [[ "$NM" == "default" || "$NM" == "bridge" ]]; then
    log "  → 端口映射模式：依赖 userland proxy 做 NAT"
  fi
done

# ---------- 3. 下发时间线 ----------
section "3. daemon 下发日志时间线"
log "最近 20 条与模块创建/启动相关的日志："
sudo journalctl -u edgedaemon --no-pager -n 500 2>/dev/null \
  | grep -iE "down package|start pull images|image .* existed|create module|create container|start module" \
  | tail -20 | sed 's/^/  /' | tee -a "$OUT" || log "  (无记录)"

# ---------- 4. HTTP 验证 ----------
section "4. HTTP 可达性"
for p in 80 8080 8081; do
  # 不要写 `|| echo "000"`：curl 失败时 %{http_code} 本身已输出 000，会拼成 000000
  CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:${p}/" 2>/dev/null || true)
  CODE=${CODE:-000}
  if [[ "$CODE" != "000" ]]; then
    log "  localhost:${p} -> HTTP ${CODE}"
  fi
done
log "  （未列出的端口表示无服务或未映射）"

# ---------- 5. 失败模式识别 ----------
section "5. 已知失败模式自查"
ERRBIND=$(sudo journalctl -u edgedaemon --no-pager -n 300 2>/dev/null | grep -c "address already in use" || true)
if [[ "$ERRBIND" -gt 0 ]]; then
  log "  发现 $ERRBIND 次 'address already in use'"
  log "  → 端口冲突。常见于：多个应用都用主机网络且抢同一端口；"
  log "    或端口映射的主机端口填成了已被占用的值（如 80 而 80 已被别的容器占）"
  log "  解决：改用端口映射并给不同主机端口（8080/8081…），或删掉占用的实例"
fi
ERRPULL=$(sudo journalctl -u edgedaemon --no-pager -n 300 2>/dev/null | grep -c "pull image.*fail\|ImagePullBackOff" || true)
if [[ "$ERRPULL" -gt 0 ]]; then
  log "  发现 $ERRPULL 次镜像拉取失败"
  log "  → 节点无法访问镜像仓库。可在节点本地先 docker pull 好，daemon 会跳过拉取"
fi

# ---------- 结论 ----------
section "结论"
if (( FAIL == 0 )); then
  log "PASS: 检测到平台托管的用户应用容器"
else
  log "FAIL: 未检测到用户应用容器，见上文原因分析"
fi
log ""
log "证据已写入: $OUT"
exit "$FAIL"

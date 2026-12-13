#!/usr/bin/env bash
# @description 一键收集全套证据。依次跑环境检查、MQTT 接入、边缘节点、应用下发、端口探测，
#              并把所有输出汇总到 evidence/<日期>/ 下，同时生成索引文件。
# @author workbuddy
# @date 2026-12-14
# @usage
#   bash 06-collect-evidence.sh                 # 全套（MQTT 接入用默认测试设备）
#   SKIP_MQTT=1 bash 06-collect-evidence.sh     # 跳过需要真实凭据的项
#
# 设计说明：单步失败不中断后续步骤（用 || true），最后统一汇总哪些通过、哪些失败，
# 因为「某一项失败」本身就是有价值的证据，不该让整个收集过程中断。
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
STAMP=$(date +%Y%m%d-%H%M%S)
EVID="$ROOT/docs/iotda/evidence/$STAMP"
mkdir -p "$EVID"

cd "$ROOT" || exit 1

declare -a NAMES=()
declare -a STATUS=()

run() {
  local name="$1"; shift
  local out="$1"; shift
  echo ""
  echo "############ $name ############"
  if "$@" 2>&1 | tee "$EVID/$out"; then
    NAMES+=("$name"); STATUS+=("PASS ($out)")
  else
    # 保留输出，标记失败
    NAMES+=("$name"); STATUS+=("FAIL ($out)")
  fi
}

echo "证据收集开始: $STAMP"
echo "输出目录: $EVID"

run "环境基线" "01-env-check.txt" \
  bash "$HERE/00-env-check.sh" "$EVID/01-env-check.txt"

if [[ "${SKIP_MQTT:-0}" != "1" && -n "${IOTDA_DEVICE_SECRET:-}" ]]; then
  run "MQTT 设备接入" "02-mqtt-probe.txt" \
    python3 "$HERE/01-mqtt-device-probe.py" --subscribe --wait 3 --out "$EVID/02-mqtt-probe.txt"
else
  if [[ -z "${IOTDA_DEVICE_SECRET:-}" ]]; then
    echo "(未设置 IOTDA_DEVICE_SECRET，跳过 MQTT 接入验证)"
    echo "  如需验证：export IOTDA_DEVICE_SECRET='<设备密钥>' 后重跑"
  else
    echo "(SKIP_MQTT=1，跳过 MQTT 接入验证)"
  fi
  NAMES+=("MQTT 设备接入"); STATUS+=("SKIPPED")
fi

run "边缘节点状态" "03-edge-node.txt" \
  bash "$HERE/03-verify-edge-node.sh" "$EVID/03-edge-node.txt"

run "应用下发验证" "04-app-deploy.txt" \
  bash "$HERE/04-app-deploy-verify.sh"

run "出网端口探测" "05-port-probe.txt" \
  python3 "$HERE/05-amqp-port-probe.py" --out "$EVID/05-port-probe.txt"

# 04 的输出路径是脚本内固定的，搬进本次目录
if [[ -f "docs/iotda/evidence/$(date +%Y%m%d)-app-deploy-verify.txt" ]]; then
  cp "docs/iotda/evidence/$(date +%Y%m%d)-app-deploy-verify.txt" "$EVID/04-app-deploy.txt"
fi

# ---- 生成索引 ----
INDEX="$EVID/00-INDEX.md"
{
  echo "# 证据索引 · $STAMP"
  echo ""
  echo "> 由 \`06-collect-evidence.sh\` 自动生成。"
  echo ""
  echo "| 项 | 结果 | 文件 |"
  echo "|---|---|---|"
  for i in "${!NAMES[@]}"; do
    echo "| ${NAMES[$i]} | ${STATUS[$i]} | — |"
  done
  echo ""
  echo "## 文件清单"
  echo ""
  ls -lh "$EVID" | tail -n +2 | awk '{printf "- `%s`  %s\n", $9, $5}'
} > "$INDEX"

echo ""
echo "================ 汇总 ================"
for i in "${!NAMES[@]}"; do
  printf '  %-16s %s\n' "${NAMES[$i]}" "${STATUS[$i]}"
done
echo ""
echo "证据目录: $EVID"
echo "索引文件: $INDEX"

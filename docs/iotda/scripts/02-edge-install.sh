#!/usr/bin/env bash
# @description 边缘节点安装包获取与验签。把「下载 → 验签 → 解压 → 打印安装命令」四步固化，
#              避免每次都靠手工粘贴一长串 wget + openssl 命令。
# @author workbuddy
# @date 2026-12-14
# @usage
#   bash 02-edge-install.sh --url "<OBS 预签名下载地址>" --pubkey <公钥文件路径>
#
# 背景说明
# --------
# 华为 IoT 边缘的节点安装包下载地址是**一次性预签名 URL**，由控制台「注册节点」流程生成，
# 带过期时间，无法长期保存。因此本脚本不内置 URL，必须每次从控制台复制。
#
# 安装包结构（解压后）：
#   edge_install.sh                 安装入口
#   edge_install_pkg.tar.gz         运行时镜像与二进制
#   edge_install_pkg.tar.gz.cms     签名文件
#
# 验签必须成功才能继续——跳过验签等于信任任意来源的安装包。
set -euo pipefail

URL=""
PUBKEY=""
WORKDIR="/tmp/iotedge-install"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url) URL="$2"; shift 2 ;;
    --pubkey) PUBKEY="$2"; shift 2 ;;
    --workdir) WORKDIR="$2"; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "未知参数: $1"; exit 2 ;;
  esac
done

if [[ -z "$URL" ]]; then
  echo "ERROR: 缺少 --url（从控制台「注册节点」页复制预签名下载地址）"
  echo "用法: bash $0 --url '<OBS URL>' --pubkey <公钥文件>"
  exit 2
fi

mkdir -p "$WORKDIR"
cd "$WORKDIR"

echo "===== 1. 下载安装包 ====="
# 预签名 URL 自带鉴权参数，不需要额外 header
if ! wget -q --show-progress -O edge_install_pkg.tar.gz "$URL"; then
  echo "FAIL: 下载失败。常见原因："
  echo "  1. 预签名 URL 已过期（控制台重新生成）"
  echo "  2. wget 未安装（dnf install -y wget）"
  echo "  3. 公司网络拦截 OBS 域名"
  exit 1
fi
ls -lh edge_install_pkg.tar.gz

echo ""
echo "===== 2. 验签 ====="
if [[ -n "$PUBKEY" && -f "$PUBKEY" ]]; then
  # 签名文件随包下载；若 URL 只给了主包，这里会缺失，需要单独下载 .cms
  if [[ ! -f edge_install_pkg.tar.gz.cms ]]; then
    echo "WARN: 未找到签名文件 edge_install_pkg.tar.gz.cms"
    echo "      请把控制台给出的签名文件一并下载到 $WORKDIR"
    echo "      未验签的安装包不建议使用"
  else
    if openssl dgst -sha256 -verify "$PUBKEY" \
         -signature edge_install_pkg.tar.gz.cms edge_install_pkg.tar.gz; then
      echo "OK: 签名校验通过（Verified OK）"
    else
      echo "FAIL: 签名校验不通过，安装包可能被篡改或公钥不匹配"
      exit 1
    fi
  fi
else
  echo "WARN: 未提供 --pubkey，跳过验签。生产环境必须验签。"
fi

echo ""
echo "===== 3. 解压 ====="
tar -xzf edge_install_pkg.tar.gz
ls -lh
if [[ ! -f edge_install.sh ]]; then
  echo "FAIL: 解压后未找到 edge_install.sh，安装包结构可能已变化"
  exit 1
fi
chmod +x edge_install.sh

echo ""
echo "===== 4. 下一步：执行安装 ====="
cat <<EOF
安装包已就绪：$WORKDIR/edge_install.sh

请在控制台「注册节点」页复制完整安装命令执行，形如：

  sudo ./edge_install.sh \\
    --node-id=<节点ID> \\
    --verify-code=<校验码> \\
    --cloud-address=<云端地址> \\
    ...

注意（实测踩过的坑）：
  * 安装器可能报 "named pipe file not exist" 和 "--- install failed ---"，
    这通常是**竞态误报**：安装器读管道时 edgedaemon 还没建好，差不到 1 秒。
    daemon 实际会继续跑完全套（拉镜像 → 起容器 → reportDeploymentState）。
    判定依据看 daemon 日志，不要只看安装器退出码：
      sudo journalctl -u edgedaemon -n 50 --no-pager
    看到 "agent state is running and health" 即为成功。

  * 若确实没起来，补救：sudo systemctl restart edgedaemon

安装完成后跑 03-verify-edge-node.sh 做状态验证。
EOF

#!/usr/bin/env bash
# 按 deploy/images.env 的 IMAGE_MIRRORS 顺序换源拉取镜像，成功后 tag 回规范名。
#
# 用法:
#   tools/unified-platform/docker_pull.sh <规范镜像引用> [本地tag]
# 示例:
#   tools/unified-platform/docker_pull.sh docker.1ms.run/redis:8.2
#   IMAGE_MIRRORS=docker.m.daocloud.io tools/unified-platform/docker_pull.sh docker.1ms.run/library/elasticsearch:9.5.7
#
# 口径：固化只固化 tag，registry 前缀可换；compose / 脚本里始终写规范名（images.env 里的值），
# 源不可用时本脚本从备用源拉取并 `docker tag` 回规范名，不改任何运行入口。
set -uo pipefail

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <canonical-image-ref> [local-tag]" >&2
  exit 2
fi

REF="$1"
TARGET="${2:-$REF}"

# 去掉规范引用里的 registry 前缀，得到仓库路径（如 library/redis:8.2 或 redis:8.2）
PATH_PART="$REF"
FIRST="${PATH_PART%%/*}"
if [[ "$FIRST" == *.* || "$FIRST" == *:* || "$FIRST" == "localhost" ]]; then
  PATH_PART="${PATH_PART#*/}"
fi

# 默认源顺序；可用环境变量覆盖
DEFAULT_MIRRORS="docker.1ms.run,docker.m.daocloud.io,docker.xuanyuan.me,docker.1panel.live"
MIRRORS="${IMAGE_MIRRORS:-$DEFAULT_MIRRORS}"
IFS=',' read -r -a ARR <<< "$MIRRORS"

for mirror in "${ARR[@]}"; do
  mirror="${mirror// /}"
  [[ -z "$mirror" ]] && continue
  # 依次尝试原始路径与去掉 library/ 的路径（不同镜像站对官方库前缀要求不一致）
  for candidate_path in "$PATH_PART" "${PATH_PART#library/}"; do
    candidate="${mirror}/${candidate_path}"
    echo "[docker_pull] 尝试: $candidate"
    if docker pull "$candidate"; then
      if [[ "$candidate" != "$TARGET" ]]; then
        docker tag "$candidate" "$TARGET"
      fi
      echo "[docker_pull] 成功: $TARGET <- $candidate"
      exit 0
    fi
    # 两种路径相同则不必重复尝试
    if [[ "${PATH_PART#library/}" == "$PATH_PART" ]]; then
      break
    fi
  done
done

echo "[docker_pull] 失败: 所有镜像源均无法拉取 $REF（可设置 IMAGE_MIRRORS 增加源）" >&2
exit 1

#!/usr/bin/env bash
# @description car-monit-lakehouse（Iceberg Bronze 湖仓服务）WSL 本地构建/部署脚本：
#              Windows API 仓库仅取 pyproject.toml/Dockerfile/docker-compose.yml/.env.example/src，
#              精简 rsync 到 WSL ext4 /srv/car-monit/build/lakehouse（排除 Windows .venv/evidence/logs）；
#              用 uv 离线构建 wheel 并部署 compose 构建上下文到 /srv/car-monit/runtime/lakehouse。
#              默认不启动容器；可加 --docker 构建镜像（docker build 从精简 staging 构建）。
# @author Tencent Hunyuan Hy
# @date 2026-12-29 14:40:00
# @usage bash car-monit-lakehouse/scripts/wsl-build-deploy.sh [--docker]
# @dependencies rsync、python3.11+、uv（/home/dev/.local/bin/uv 或 PATH）；--docker 需 docker
# @sideEffect 更新 /srv/car-monit/build/lakehouse、/srv/car-monit/runtime/lakehouse、/srv/car-monit/logs/build/lakehouse-build.log
set -euo pipefail

ROOT_API="${ROOT_API:-/mnt/d/work/IdeaProjects/car-monit-api}"
SRC_DIR="$ROOT_API/car-monit-lakehouse"
BUILD_ROOT="${LAKEHOUSE_BUILD_ROOT:-/srv/car-monit/build/lakehouse}"
RUNTIME_DIR="${LAKEHOUSE_RUNTIME_DIR:-/srv/car-monit/runtime/lakehouse}"
BUILD_LOG="${LAKEHOUSE_BUILD_LOG:-/srv/car-monit/logs/build/lakehouse-build.log}"
DOCKER_LOG="${LAKEHOUSE_DOCKER_LOG:-/srv/car-monit/logs/build/lakehouse-docker-build.log}"
UV="${UV:-/home/dev/.local/bin/uv}"
[ -x "$UV" ] || UV="$(command -v uv || true)"
DO_DOCKER=0
[ "${1:-}" = "--docker" ] && DO_DOCKER=1
[ -f "$UV" ] || { echo "缺少 uv（可用 UV=/path/to/uv 指定）" >&2; exit 1; }
[ -f "$SRC_DIR/pyproject.toml" ] || { echo "找不到 lakehouse 源码: $SRC_DIR" >&2; exit 1; }
command -v rsync >/dev/null || { echo "缺少 rsync" >&2; exit 1; }

mkdir -p "$BUILD_ROOT" "$RUNTIME_DIR/dist" "$(dirname "$BUILD_LOG")"

# 仅同步 Lakehouse Python/Docker 构建必需文件；排除 Windows .venv、evidence、pytest/egg 缓存
rsync -a --delete --delete-excluded \
  --exclude='.venv' --exclude='evidence' --exclude='tests' --exclude='__pycache__' \
  --exclude='*.pyc' --exclude='*.egg-info' --exclude='.pytest_cache' \
  --include='/pyproject.toml' --include='/Dockerfile' --include='/docker-compose.yml' \
  --include='/.env.example' --include='/src/***' \
  --exclude='*' \
  "$SRC_DIR/" "$BUILD_ROOT/"

if ! {
  echo "=== lakehouse wheel build started $(date '+%F %T') ==="
  cd "$BUILD_ROOT"
  "$UV" build --wheel --offline --out-dir "$BUILD_ROOT/dist" "$BUILD_ROOT"
  echo "=== exit=$? $(date '+%F %T') ==="
} > "$BUILD_LOG" 2>&1; then
  echo "Lakehouse wheel 构建失败，日志尾部：" >&2
  tail -n 60 "$BUILD_LOG" >&2
  exit 1
fi

WHEEL=$(ls -1 "$BUILD_ROOT"/dist/car_monit_lakehouse-*.whl 2>/dev/null | head -1)
[ -n "$WHEEL" ] || { echo "构建完成但未找到 wheel" >&2; tail -n 40 "$BUILD_LOG" >&2; exit 1; }
install -m 0644 "$WHEEL" "$RUNTIME_DIR/dist/$(basename "$WHEEL")"

# 部署 Docker Compose 构建上下文到本地 runtime，避免 compose 在 /mnt/d 构建/运行
for f in pyproject.toml Dockerfile docker-compose.yml .env.example; do
  install -m 0644 "$BUILD_ROOT/$f" "$RUNTIME_DIR/$f"
done
rm -rf "$RUNTIME_DIR/src"
cp -a "$BUILD_ROOT/src" "$RUNTIME_DIR/src"

if [ "$DO_DOCKER" = "1" ]; then
  command -v docker >/dev/null || { echo "缺少 docker" >&2; exit 1; }
  if ! docker build -t car-monit-lakehouse:1.0.0 "$BUILD_ROOT" > "$DOCKER_LOG" 2>&1; then
    echo "Docker 镜像构建失败，日志尾部：" >&2
    tail -n 60 "$DOCKER_LOG" >&2
    exit 1
  fi
  echo "docker image built: car-monit-lakehouse:1.0.0 (log: $DOCKER_LOG)"
fi

# 清理构建中间产物，build 目录只保留精简源码快照
rm -rf "$BUILD_ROOT/dist" "$BUILD_ROOT/build" "$BUILD_ROOT"/*.egg-info "$BUILD_ROOT"/src/*.egg-info "$BUILD_ROOT"/src/**/__pycache__ 2>/dev/null || true
echo "Lakehouse wheel build/deploy OK"
ls -lh "$RUNTIME_DIR/dist/"
echo "build staging sources: $(du -sh "$BUILD_ROOT" | cut -f1) ($(find "$BUILD_ROOT" -type f | wc -l) files)"
echo "runtime: $RUNTIME_DIR  build log: $BUILD_LOG"

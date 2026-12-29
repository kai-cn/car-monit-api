#!/usr/bin/env bash
# @description 将 Windows API 仓库中 Maven 构建必需文件（API 根 pom、unified-contract、car-monit-flink）
#              精简 rsync 到 WSL 本地 ext4 staging 后构建 Flink 各模块；部署 jar/archive classes/scripts
#              到 /srv/car-monit/runtime/flink，日志到 /srv/car-monit/logs/flink（build 目录只做构建，不用于运行）。
# @author Tencent Hunyuan Hy
# @date 2026-12-29 14:40:00
# @usage bash car-monit-flink/scripts/wsl/build-flink.sh
# @dependencies JDK 21、Maven 3.6.3+、rsync；Windows 仓库 /mnt/d/work/IdeaProjects/car-monit-api
# @sideEffect 更新 /srv/car-monit/build/flink、/srv/car-monit/runtime/flink、Windows 仓库 Flink target jar
set -euo pipefail

ROOT_API="${ROOT_API:-/mnt/d/work/IdeaProjects/car-monit-api}"
BUILD_ROOT="${FLINK_BUILD_ROOT:-/srv/car-monit/build/flink}"
RUNTIME_DIR="${FLINK_RUNTIME_DIR:-/srv/car-monit/runtime/flink}"
LOG_DIR="${FLINK_LOG_DIR:-/srv/car-monit/logs/flink}"
BUILD_LOG="${FLINK_BUILD_LOG:-/srv/car-monit/logs/build/flink-build.log}"
OLD_DEPLOY=/srv/car-monit/flink-deploy
JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21}"

[ -x "$JAVA_HOME/bin/java" ] || { echo "缺少 JDK 21: $JAVA_HOME/bin/java" >&2; exit 1; }
[ -f "$ROOT_API/car-monit-flink/pom.xml" ] || { echo "找不到 Flink 源码: $ROOT_API/car-monit-flink" >&2; exit 1; }
command -v rsync >/dev/null || { echo "缺少 rsync" >&2; exit 1; }
mkdir -p "$BUILD_ROOT" "$RUNTIME_DIR" "$LOG_DIR" "$(dirname "$BUILD_LOG")"
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"

# 只同步 Flink Maven 源码与 unified-contract（archive 模块依赖）；不复制 API 多语言子工程/文档/日志
rsync -a --delete --delete-excluded \
  --exclude='target' --exclude='*.iml' --exclude='.idea' --exclude='logs' --exclude='*.log' \
  --include='/pom.xml' \
  --include='/pro-base-common/' --include='/pro-base-common/pom.xml' \
  --include='/pro-business-api/' --include='/pro-business-api/pom.xml' \
  --include='/unified-contract/***' \
  --include='/car-monit-flink/' --include='/car-monit-flink/pom.xml' \
  --include='/car-monit-flink/flink-*/' \
  --include='/car-monit-flink/flink-*/pom.xml' \
  --include='/car-monit-flink/flink-*/src/***' \
  --exclude='*' \
  "$ROOT_API/" "$BUILD_ROOT/"

set +e
{
  echo "=== started $(date '+%F %T') ==="
  echo "=== stage unified-contract (for flink-trail-archive) ==="
  mvn -B -ntp -f "$BUILD_ROOT/pom.xml" -pl unified-contract -am install -DskipTests
  rc1=$?
  if [ "$rc1" -ne 0 ]; then echo "unified-contract build failed rc=$rc1"; exit "$rc1"; fi
  echo "=== build car-monit-flink ==="
  mvn -B -ntp -f "$BUILD_ROOT/car-monit-flink/pom.xml" package -DskipTests
  echo "=== exit=$? $(date '+%F %T') ==="
} > "$BUILD_LOG" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo "Flink 构建失败，日志尾部：" >&2
  tail -n 80 "$BUILD_LOG" >&2
  exit "$rc"
fi

# 部署模块 jar 到 runtime/flink，并回写 Windows 仓库 target（保持与原构建产物位置兼容）
shopt -s nullglob
for d in "$BUILD_ROOT"/car-monit-flink/flink-*; do
  mod="$(basename "$d")"
  for jar in "$d"/target/"$mod"-*.jar; do
    base="$(basename "$jar")"
    case "$base" in original-*) continue ;; esac
    install -m 0644 "$jar" "$RUNTIME_DIR/$base"
    mkdir -p "$ROOT_API/car-monit-flink/$mod/target"
    install -m 0644 "$jar" "$ROOT_API/car-monit-flink/$mod/target/$base"
  done
done
shopt -u nullglob

# Iceberg ArchiveJob 运行所需 classes + runtime classpath（在所有 target 清理前生成）
ARCH_TARGET="$BUILD_ROOT/car-monit-flink/flink-trail-archive/target"
[ -d "$ARCH_TARGET/classes" ] || { echo "缺少 archive classes: $ARCH_TARGET/classes" >&2; exit 1; }
rm -rf "$RUNTIME_DIR/archive-classes"
cp -a "$ARCH_TARGET/classes" "$RUNTIME_DIR/archive-classes"
rm -f "$RUNTIME_DIR/archive.cp"
mvn -B -ntp -f "$BUILD_ROOT/car-monit-flink/flink-trail-archive/pom.xml" \
  dependency:build-classpath -Dmdep.outputFile="$RUNTIME_DIR/archive.cp" -DincludeScope=runtime \
  >> "$BUILD_LOG" 2>&1 || { echo "生成 archive.cp 失败，查看 $BUILD_LOG" >&2; exit 1; }

# 部署运维脚本到 runtime/flink（旧 /srv/car-monit/flink-deploy 迁移为兼容符号链接，避免两套目录）
for s in "$ROOT_API/car-monit-flink/scripts/wsl/"*.sh; do
  install -m 0755 "$s" "$RUNTIME_DIR/$(basename "$s")"
done
if [ -d "$OLD_DEPLOY" ] && [ ! -L "$OLD_DEPLOY" ]; then
  [ -f "$OLD_DEPLOY/flink-trail-job.log" ] && cp -p "$OLD_DEPLOY/flink-trail-job.log" "$LOG_DIR/flink-trail-job.prev.log" || true
  rm -rf "$OLD_DEPLOY"
fi
[ -e "$OLD_DEPLOY" ] && [ ! -L "$OLD_DEPLOY" ] || ln -sfn "$RUNTIME_DIR" "$OLD_DEPLOY"

# 清理 staging target，build 目录只保留精简源码快照
find "$BUILD_ROOT" -type d -name target -prune -exec rm -rf {} +
echo "Flink build OK"
ls -lh "$RUNTIME_DIR"/*.jar 2>/dev/null | head -20
echo "build staging sources: $(du -sh "$BUILD_ROOT" | cut -f1) ($(find "$BUILD_ROOT" -type f | wc -l) files)"
echo "runtime: $RUNTIME_DIR  logs: $LOG_DIR  build log: $BUILD_LOG"

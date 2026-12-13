#!/usr/bin/env bash
# ============================================================================
# PG 18.7 + Citus 14.2 columnar 基准环境：一键拉起
#
# 为什么单独一个脚本
# ------------------
# 1 亿行基准的环境准备有 4 个坑，每次重跑都要重新踩一遍：
#   1. `postgres:18` 镜像的 PGDATA 在 `/var/lib/postgresql/18/docker`，
#      不是 `/var/lib/postgresql/data`——配置文件写错位置，`shared_preload_libraries`
#      静默不生效，`CREATE EXTENSION citus` 报 "citus must be loaded via
#      shared_preload_libraries"。
#   2. citus 不在 PGDG 源里，必须加 `install.citusdata.com` 的源。
#   3. `citus_columnar` 是**第二个** extension，只装 citus 建不了列存表。
#   4. 容器默认 `shm-size=64m`，1 亿行 COPY 会因并行 worker 抢不到共享内存而变慢，
#      要显式抬到 1g。
#
# 幂等：容器已存在则复用，扩展已装则跳过。可以反复跑。
#
# 用法
# ----
#   bash scripts/pg18-bench-setup.sh            # 起环境
#   bash scripts/pg18-bench-setup.sh --reset    # 删容器重建
#
# 依赖：docker、外网（拉镜像 + citus apt 源）
# ============================================================================
set -uo pipefail

CONTAINER=pg18bench
IMAGE=docker.1ms.run/library/postgres:18.7
PORT=55418
DB=bench
PASSWORD=bench
RESET=0
# 容器可写层落在 /var/lib/docker，很多环境只给它 10G——1 亿行 heap 表就 ~10.6G，
# 直接把盘写满，COPY 中途报 "No space left on device"。所以 PGDATA 和造数文件
# 都 bind mount 到宿主的大盘上。
DATA_ROOT="${DATA_ROOT:-/workspace/.pgbench}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --reset) RESET=1; shift ;;
    --container) CONTAINER="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --data-root) DATA_ROOT="$2"; shift 2 ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
done

log() { echo "[setup] $*"; }
die() { echo "[setup] FATAL: $*" >&2; exit 1; }

command -v docker >/dev/null || die "docker 不可用"

if [[ "$RESET" == "1" ]]; then
  log "删除旧容器 $CONTAINER"
  docker rm -f "$CONTAINER" >/dev/null 2>&1
fi

if docker inspect "$CONTAINER" >/dev/null 2>&1; then
  if [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" != "true" ]]; then
    log "容器存在但已停止，重新启动"
    docker start "$CONTAINER" >/dev/null
  else
    log "容器已在运行，复用"
  fi
else
  log "拉取镜像 $IMAGE"
  docker pull "$IMAGE" >/dev/null 2>&1 || die "拉镜像失败（检查网络或镜像仓库可达性）"
  mkdir -p "$DATA_ROOT/pgdata" "$DATA_ROOT/tmp"
  # 宿主目录默认 755，覆盖容器 /tmp 后丢掉 1777 粘滞位，apt 降权到 _apt 用户
  # 写临时文件会 Permission denied（表现为 "Unable to locate package curl"）。
  chmod 1777 "$DATA_ROOT/tmp"
  log "创建容器（PGDATA=$DATA_ROOT/pgdata，tmp=$DATA_ROOT/tmp）"
  docker run -d --name "$CONTAINER" \
    -e POSTGRES_PASSWORD="$PASSWORD" -e POSTGRES_DB="$DB" \
    -p "${PORT}:5432" --shm-size=1g \
    -v "$DATA_ROOT/pgdata:/var/lib/postgresql/18/docker" \
    -v "$DATA_ROOT/tmp:/tmp" \
    "$IMAGE" >/dev/null || die "创建容器失败"
fi

log "等待 PG 就绪"
for i in $(seq 1 40); do
  if docker exec "$CONTAINER" pg_isready -U postgres -d "$DB" >/dev/null 2>&1; then
    break
  fi
  sleep 1
  [[ "$i" == "40" ]] && die "PG 40s 内未就绪"
done

# ---------------------------------------------------------------------------
# citus 14.2：从 citusdata 官方源装
# ---------------------------------------------------------------------------
if ! docker exec "$CONTAINER" test -f /usr/lib/postgresql/18/lib/citus.so; then
  log "安装 citus 14.2（首次约 1-3 分钟）"
  docker exec "$CONTAINER" bash -lc '
    set -e
    apt-get update -qq >/dev/null 2>&1 || true
    apt-get install -y -qq curl ca-certificates >/dev/null 2>&1
    curl -fsSL https://install.citusdata.com/community/deb.sh | bash >/dev/null 2>&1
    apt-get update -qq >/dev/null 2>&1
    apt-get install -y -qq postgresql-18-citus-14.2 >/dev/null 2>&1
    test -f /usr/lib/postgresql/18/lib/citus.so
  ' || die "citus 安装失败（检查 install.citusdata.com 可达性）"
else
  log "citus 已安装，跳过"
fi

# ---------------------------------------------------------------------------
# 参数：PGDATA 路径随镜像版本变，用 `show data_directory` 问出来，不硬编码
# ---------------------------------------------------------------------------
CONF=$(docker exec "$CONTAINER" psql -U postgres -Atc "show config_file" 2>/dev/null)
[[ -n "$CONF" ]] || die "拿不到 config_file"
log "配置文件：$CONF"

if ! docker exec "$CONTAINER" grep -q "shared_preload_libraries = 'citus'" "$CONF"; then
  log "写入基准参数（shared_preload_libraries / shared_buffers / WAL）"
  docker exec "$CONTAINER" bash -lc "cat >> '$CONF' <<'EOF'

# ---- pg18-columnar-100m bench ----
shared_preload_libraries = 'citus'
shared_buffers = 2GB
work_mem = 32MB
maintenance_work_mem = 512MB
max_wal_size = 8GB
checkpoint_timeout = 10min
synchronous_commit = on
fsync = on
full_page_writes = on
max_parallel_workers_per_gather = 4
max_parallel_maintenance_workers = 4
EOF"
  log "重启容器使参数生效"
  docker restart "$CONTAINER" >/dev/null
  for i in $(seq 1 40); do
    docker exec "$CONTAINER" pg_isready -U postgres -d "$DB" >/dev/null 2>&1 && break
    sleep 1
    [[ "$i" == "40" ]] && die "重启后 PG 未就绪"
  done
else
  log "参数已写入，跳过"
fi

# ---------------------------------------------------------------------------
# 扩展
# ---------------------------------------------------------------------------
log "创建扩展"
# 必须带 -i：不加 -i 时 docker exec 不接 stdin，heredoc 里的 SQL 全被丢掉，
# psql 从 /dev/null 读到 EOF 直接 exit 0——脚本"成功"但一个扩展都没建。
docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -v ON_ERROR_STOP=1 -q <<'SQL' || die "建扩展失败"
CREATE EXTENSION IF NOT EXISTS citus;
CREATE EXTENSION IF NOT EXISTS citus_columnar;
SQL

log "环境就绪："
docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -At -F' | ' <<'SQL'
SELECT 'pg', current_setting('server_version');
SELECT 'citus', extversion FROM pg_extension WHERE extname='citus';
SELECT 'columnar', extversion FROM pg_extension WHERE extname='citus_columnar';
SELECT 'shared_buffers', current_setting('shared_buffers');
SELECT 'preload', current_setting('shared_preload_libraries');
SQL

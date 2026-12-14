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
# 用固化镜像：citus 装在镜像层，`docker rm` 重建容器不会丢。
# 直接跑官方 postgres:18.7 会在容器重建后报
#   FATAL: could not access file "citus"
# 因为 PGDATA 里写死了 shared_preload_libraries='citus'，而扩展 .so 在可写层。
IMAGE="${IMAGE:-car-monit/pg18-citus:14.2}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_DOCKERFILE="$SCRIPT_DIR/Dockerfile.pg18-citus"
PORT=55418
DB=bench
PASSWORD=bench
RESET=0
# 容器可写层落在 /var/lib/docker，很多环境只给它 10G——1 亿行 heap 表就 ~10.6G，
# 直接把盘写满，COPY 中途报 "No space left on device"。所以 PGDATA 和造数文件
# 都 bind mount 到宿主的大盘上。
DATA_ROOT="${DATA_ROOT:-/workspace/.pgbench}"
# shared_buffers 是"索引装不装得下"的唯一自变量：26 号文档 §6 第 6 条的生产建议
# 就是"索引数按能否装进 shared_buffers 定"，但当时只测了 2 GB 一档。
# 重测必须能改这一档，所以不再硬编码；默认仍是历史口径 2 GB，保证旧证据可复现。
SHARED_BUFFERS="${SHARED_BUFFERS:-2GB}"
WORK_MEM="${WORK_MEM:-32MB}"
MAINTENANCE_WORK_MEM="${MAINTENANCE_WORK_MEM:-4GB}"
MAX_WAL_SIZE="${MAX_WAL_SIZE:-8GB}"
# 并行查询/建索引吃的是动态共享内存，容器默认 64 MB 会直接报
# "could not resize shared memory segment"。shared_buffers 抬大时一并抬它。
SHM_SIZE="${SHM_SIZE:-1g}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --reset) RESET=1; shift ;;
    --container) CONTAINER="$2"; shift 2 ;;
    --image) IMAGE="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --data-root) DATA_ROOT="$2"; shift 2 ;;
    --shared-buffers) SHARED_BUFFERS="$2"; shift 2 ;;
    --work-mem) WORK_MEM="$2"; shift 2 ;;
    --maintenance-work-mem) MAINTENANCE_WORK_MEM="$2"; shift 2 ;;
    --max-wal-size) MAX_WAL_SIZE="$2"; shift 2 ;;
    --shm-size) SHM_SIZE="$2"; shift 2 ;;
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

# 镜像不存在就本地构建：citus 在镜像层，容器重建不会丢。
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  log "镜像 $IMAGE 不存在，从 Dockerfile 构建（约 1-2 分钟）"
  docker build -f "$IMAGE_DOCKERFILE" -t "$IMAGE" "$SCRIPT_DIR" >/dev/null 2>&1 \
    || die "镜像构建失败；可手工执行：docker build -f $IMAGE_DOCKERFILE -t $IMAGE $SCRIPT_DIR"
fi
# 不接受"看起来叫这个名字但没有 citus"的镜像：PGDATA 预加载 citus，缺 .so 会直接起不来。
if ! docker run --rm --entrypoint test "$IMAGE" -f /usr/lib/postgresql/18/lib/citus.so >/dev/null 2>&1; then
  die "镜像 $IMAGE 不含 citus.so；请重建：docker build -f $IMAGE_DOCKERFILE -t $IMAGE $SCRIPT_DIR"
fi
log "镜像 $IMAGE 已就绪（citus 固化在镜像层）"

if docker inspect "$CONTAINER" >/dev/null 2>&1; then
  if [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" != "true" ]]; then
    log "容器存在但已停止，重新启动"
    docker start "$CONTAINER" >/dev/null
  else
    log "容器已在运行，复用"
  fi
else
  mkdir -p "$DATA_ROOT/pgdata" "$DATA_ROOT/tmp"
  # 宿主目录默认 755，覆盖容器 /tmp 后丢掉 1777 粘滞位，apt 降权到 _apt 用户
  # 写临时文件会 Permission denied（表现为 "Unable to locate package curl"）。
  chmod 1777 "$DATA_ROOT/tmp"
  log "创建容器（PGDATA=$DATA_ROOT/pgdata，tmp=$DATA_ROOT/tmp）"
  docker run -d --name "$CONTAINER" \
    -e POSTGRES_PASSWORD="$PASSWORD" -e POSTGRES_DB="$DB" \
    -p "${PORT}:5432" --shm-size="$SHM_SIZE" \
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
  if [[ "$i" == "40" ]]; then
    docker logs "$CONTAINER" 2>&1 | tail -5 >&2
    die "PG 40s 内未就绪（若日志是 crash recovery，等它追平即可；若是 citus 缺失，重建镜像）"
  fi
done

# ---------------------------------------------------------------------------
# citus 14.2 已在镜像层，容器里只做幂等的 CREATE EXTENSION。
# 旧流程是容器起来后 apt 装扩展：容器一重建 .so 就没了，PGDATA 还预加载 citus，
# 于是 "could not access file citus" 起不来。现在不再走那条路。
# ---------------------------------------------------------------------------
if ! docker exec "$CONTAINER" test -f /usr/lib/postgresql/18/lib/citus.so; then
  die "容器里没有 citus.so，但镜像检查已通过——请检查是否误用了 --image 指向旧镜像"
fi
log "citus 已随镜像固化，跳过运行时安装"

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
shared_buffers = $SHARED_BUFFERS
work_mem = $WORK_MEM
# 512MB 在 1 亿行 UNIQUE 索引上会让排序落盘（实测临时文件 1.9GB，
# 单个 UNIQUE 索引近 19 分钟、进度 45%）。4GB 能把 100M 个 22B 键的
# 排序放进内存。**这个参数只影响 CREATE INDEX / VACUUM，不影响 COPY
# 与查询**，所以调大不会破坏写入吞吐与查询耗时的可比性；
# 但它会让"索引构建耗时"这一列偏乐观，报告里必须写明本口径。
maintenance_work_mem = $MAINTENANCE_WORK_MEM
max_wal_size = $MAX_WAL_SIZE
checkpoint_timeout = 10min
synchronous_commit = on
fsync = on
full_page_writes = on
max_parallel_workers_per_gather = 4
max_parallel_maintenance_workers = 8
EOF"
  log "重启容器使参数生效"
  docker restart "$CONTAINER" >/dev/null
  for i in $(seq 1 40); do
    docker exec "$CONTAINER" pg_isready -U postgres -d "$DB" >/dev/null 2>&1 && break
    sleep 1
    [[ "$i" == "40" ]] && die "重启后 PG 未就绪"
  done
else
  # 幂等不等于"写过就再也不更新"：参数值会随结论调整（本轮就把
  # maintenance_work_mem 从 512MB 调到 4GB）。只判断"有没有写过"的话，
  # 改值后重建容器仍然用旧值，而且**看起来成功了**——本轮就踩了这个坑。
  # 这里逐键 upsert：有则改值，无则追加。
  log "校准已有基准参数（值可能与脚本不同）"
  changed=0
  for kv in \
    "shared_buffers = $SHARED_BUFFERS" \
    "work_mem = $WORK_MEM" \
    "maintenance_work_mem = $MAINTENANCE_WORK_MEM" \
    "max_wal_size = $MAX_WAL_SIZE" \
    "checkpoint_timeout = 10min" \
    "synchronous_commit = on" \
    "fsync = on" \
    "full_page_writes = on" \
    "max_parallel_workers_per_gather = 4" \
    "max_parallel_maintenance_workers = 8"
  do
    key="${kv%% = *}"
    cur=$(docker exec "$CONTAINER" grep -E "^${key} = " "$CONF" | head -1)
    if [[ "$cur" != "$kv" ]]; then
      if [[ -n "$cur" ]]; then
        docker exec "$CONTAINER" sed -i "s|^${key} = .*|${kv}|" "$CONF"
      else
        echo "$kv" | docker exec -i "$CONTAINER" tee -a "$CONF" >/dev/null
      fi
      log "  $key: ${cur:-<未设置>} → $kv"
      changed=1
    fi
  done
  if [[ "$changed" == "1" ]]; then
    log "参数有变更，重启容器"
    docker restart "$CONTAINER" >/dev/null
    for i in $(seq 1 40); do
      docker exec "$CONTAINER" pg_isready -U postgres -d "$DB" >/dev/null 2>&1 && break
      sleep 1
      [[ "$i" == "40" ]] && die "重启后 PG 未就绪"
    done
  else
    log "参数与脚本一致，无需重启"
  fi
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

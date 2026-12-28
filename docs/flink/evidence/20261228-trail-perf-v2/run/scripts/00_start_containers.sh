#!/usr/bin/env bash
# 启动实测所需 Docker 容器：PG18(5433, 库 traffic) + Redis 单机(6379) + Redis 三主集群(7000/7001/7002)。
# 幂等：已存在的容器不会重复创建；Redis 集群仅在未初始化时 create。
set -euo pipefail

PG_PASS="${PG_PASS:-pg-test-2026}"
PG_IMAGE="${PG_IMAGE:-postgres:18}"
PGDATA_HOST="${PGDATA_HOST:-/workspace/pgdata}"
REDIS_IMAGE="${REDIS_IMAGE:-redis:7}"
# 2026-12-27 优化后参数（56 号文档）：3GB shared_buffers 为 8.2GB 内存下的收益拐点
PG_SHARED_BUFFERS="${PG_SHARED_BUFFERS:-3GB}"
PG_MAX_WAL_SIZE="${PG_MAX_WAL_SIZE:-16GB}"
PG_CHECKPOINT_TIMEOUT="${PG_CHECKPOINT_TIMEOUT:-60min}"
PG_WAL_LEVEL="${PG_WAL_LEVEL:-replica}"

if ! docker image inspect "$PG_IMAGE" >/dev/null 2>&1; then docker pull "$PG_IMAGE"; fi
if ! docker image inspect "$REDIS_IMAGE" >/dev/null 2>&1; then docker pull "$REDIS_IMAGE"; fi

if ! docker ps -a --format '{{.Names}}' | grep -qx cmt-pg18; then
  # 数据目录落到 /workspace 大磁盘（沙箱 /var/lib/docker 仅 9.8G，千万级数据会写满）
  mkdir -p "$PGDATA_HOST"
  chown 999:999 "$PGDATA_HOST" 2>/dev/null || true
  docker run -d --name cmt-pg18 -p 5433:5432 --shm-size=1g --memory=7g \
    -v "$PGDATA_HOST:/var/lib/postgresql" \
    -e POSTGRES_PASSWORD="$PG_PASS" -e POSTGRES_DB=traffic -e TZ=Asia/Shanghai \
    "$PG_IMAGE" -c shared_preload_libraries=pg_stat_statements -c dynamic_shared_memory_type=posix \
    -c shared_buffers="$PG_SHARED_BUFFERS" -c work_mem=128MB -c maintenance_work_mem=1GB \
    -c effective_cache_size=6GB -c max_wal_size="$PG_MAX_WAL_SIZE" -c checkpoint_timeout="$PG_CHECKPOINT_TIMEOUT" -c wal_level="$PG_WAL_LEVEL" \
    -c max_parallel_maintenance_workers=4 -c max_parallel_workers_per_gather=4 \
    -c max_worker_processes=16 -c max_parallel_workers=16 \
    -c random_page_cost=1.1 -c effective_io_concurrency=200 -c synchronous_commit=off
fi
docker start cmt-pg18 >/dev/null
for i in $(seq 1 40); do
  PGPASSWORD="$PG_PASS" psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -tAc 'select 1' >/dev/null 2>&1 && break
  sleep 1
done
PGPASSWORD="$PG_PASS" psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -tAc 'select version()'

if ! docker ps -a --format '{{.Names}}' | grep -qx redis-single; then
  docker run -d --name redis-single --network host "$REDIS_IMAGE" redis-server --appendonly no
fi
docker start redis-single >/dev/null

for port in 7000 7001 7002; do
  name="redis-cluster-$port"
  if ! docker ps -a --format '{{.Names}}' | grep -qx "$name"; then
    docker run -d --name "$name" --network host "$REDIS_IMAGE" \
      redis-server --port "$port" --cluster-enabled yes --cluster-config-file "nodes-$port.conf" \
      --cluster-node-timeout 5000 --appendonly no
  fi
  docker start "$name" >/dev/null
done
sleep 2
state=$(docker exec redis-cluster-7000 redis-cli -p 7000 cluster info 2>/dev/null | grep cluster_state | tr -d '\r' || true)
if [ "$state" != "cluster_state:ok" ]; then
  printf 'yes\n' | docker exec -i redis-cluster-7000 redis-cli -p 7000 --cluster create \
    127.0.0.1:7000 127.0.0.1:7001 127.0.0.1:7002 --cluster-replicas 0 >/dev/null || true
fi
sleep 2
docker exec redis-single redis-cli -p 6379 ping
docker exec redis-cluster-7000 redis-cli -p 7000 cluster info | grep cluster_state
echo "[00_start_containers] done"

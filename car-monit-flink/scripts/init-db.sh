#!/usr/bin/env bash
# @description 数据库初始化脚本：建 schema、7 张 ODS 表、字典表、轨迹分区表、归档表、Outbox 与索引。
#              可重复执行（IF NOT EXISTS），不会破坏已有数据。
# @author deepseek-v4.1-flash
# @date 2026-12-02
# @usage PGHOST=127.0.0.1 PGPORT=5432 PGUSER=gaussdb PGPASSWORD=*** PGDATABASE=RuoYi ./scripts/init-db.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SQL_DIR="${ROOT}/deploy/sql"

if ! command -v psql >/dev/null 2>&1; then
  echo "[init-db] 未找到 psql，请使用 GaussDB/openGauss 客户端执行以下脚本：" >&2
  ls -1 "${SQL_DIR}"/*.sql >&2
  exit 1
fi

# 05-outbox-v2.sql 必须在这里执行：轨迹 Sink 与事实行同事务写 outbox，
# 表不存在会让整个事务回滚（表现为「流水有数、轨迹表 0 行」，且只在日志里有一行 SQL 异常）。
# 04 必须一起执行：REPLICA IDENTITY / 业务时间触发器 / publication / sim_change_log 都在里面，
# 漏掉会出现「表建好了但 CDC 起不来、mutate 闸门直接抛异常」。
# 06 只建一致性对账表（search_sync_reconcile），无副作用，放最后。
for file in 01-base-tables.sql 02-trail-tables.sql 03-indexes.sql 05-outbox-v2.sql 04-cdc-v2.sql 06-search-consistency.sql; do
  echo "[init-db] 执行 ${file}"
  psql -v ON_ERROR_STOP=1 -f "${SQL_DIR}/${file}"
done

echo "[init-db] 完成。生产环境请对 8 亿级大表使用 CREATE INDEX CONCURRENTLY 并错峰执行。"

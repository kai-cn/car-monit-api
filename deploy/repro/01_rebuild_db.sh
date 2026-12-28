#!/usr/bin/env bash
# 从零重建实测库（traffic）：jl_data01（opt2 切名后正式表） + carmonit（backend 元数据）。
# 注意：会 DROP SCHEMA jl_data01 / carmonit，仅用于复现环境。
#
# 前置：PG18 容器 cmt-pg18 已运行（127.0.0.1:5433, postgres/pg-test-2026, 库 traffic）
# 输入：docs/jl_data01-26-11-30.sql（legacy 56 表 dump）
#       car-monit-backend/runtime-logs/pg-migration/out/01-ddl.sql（carmonit 9 表 DDL）
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
API_ROOT="$(cd "$HERE/../.." && pwd)"
BACKEND_ROOT="${BACKEND_ROOT:-/workspace/car-monit-backend}"
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
PSQL=(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1)
DUMP="${DUMP:-$API_ROOT/docs/jl_data01-26-11-30.sql}"
SHIM="$API_ROOT/docs/flink/evidence/20261224-opt2-migration/scripts/00_pg18_compat_shim.sql"

echo "[1/8] 重建 schema jl_data01"
"${PSQL[@]}" -c "DROP SCHEMA IF EXISTS jl_data01 CASCADE; CREATE SCHEMA jl_data01;"

echo "[2/8] 应用 PG18 兼容 shim（必须在 dump 之前：int1 domain + pg_systimestamp()）"
"${PSQL[@]}" -f "$SHIM" >/dev/null

echo "[3/8] 恢复 legacy dump（56 表）"
"${PSQL[@]}" -f "$DUMP" >/dev/null

echo "[4/8] 执行 opt2 迁移（雪花 big_id + opt2 表结构）"
python3 "$API_ROOT/deploy/sql/legacy/opt2/migrate_opt2.py"

echo "[5/8] 执行 opt2 校验（期望全部 passed / 0 failed）"
python3 "$API_ROOT/deploy/sql/legacy/opt2/validate_opt2.py"

echo "[6/8] 执行 004_cutover.sql（opt2 表切为正式原名，legacy 保留为 *_legacy）"
"${PSQL[@]}" -f "$API_ROOT/deploy/sql/legacy/opt2/004_cutover.sql"

echo "[7/8] 重建 carmonit schema（9 张 sys_* + 种子 + 字典拷贝）"
"${PSQL[@]}" -c "DROP SCHEMA IF EXISTS carmonit CASCADE; CREATE SCHEMA carmonit;"
"${PSQL[@]}" -f "$BACKEND_ROOT/runtime-logs/pg-migration/out/01-ddl.sql" >/dev/null
python3 "$HERE/seed_carmonit.py"
python3 "$HERE/copy_dict_tables.py"

echo "[8/8] 补建 ctl schema 与 jl_data01.dim_plate_color"
bash "$HERE/00_init_ctl_dim.sh"

echo "[9/9] 轨迹链路测试夹具：Redis car_list_jc 重点车 + car_info 样例行"
docker exec redis-single redis-cli -p 6379 SET 'car_list_jc' \
  '[{"@type":"com.ruoyi.base.domain.CarVO","carId":"opt2test001","carNo":"赣CBR056"}]' >/dev/null
"${PSQL[@]}" -c "INSERT INTO carmonit.car_info (id, car_no, status) VALUES ('opt2test001', '赣CBR056', '0') ON CONFLICT (id) DO NOTHING;"

echo "[01_rebuild_db] done"

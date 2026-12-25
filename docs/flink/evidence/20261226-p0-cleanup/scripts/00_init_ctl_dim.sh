#!/usr/bin/env bash
# 幂等补建 ctl schema（deploy/sql/unified-platform/ctl/V1__baseline.sql）
# 与 jl_data01.dim_plate_color（API 启动字典），消除启动期 ERROR。
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
PSQL=(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1)
"${PSQL[@]}" -c "CREATE SCHEMA IF NOT EXISTS ctl;"
"${PSQL[@]}" -f "$HERE/../sql/unified-platform/ctl/V1__baseline.sql" >/dev/null
"${PSQL[@]}" -f "$HERE/dim_plate_color.sql"
echo "[00_init_ctl_dim] done"

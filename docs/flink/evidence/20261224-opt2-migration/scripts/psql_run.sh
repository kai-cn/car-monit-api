#!/usr/bin/env bash
# 在 WSL 中执行 SQL 文件（traffic@127.0.0.1:5433，ON_ERROR_STOP=1）
set -euo pipefail
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
export PGCLIENTENCODING=UTF8
psql -h 127.0.0.1 -p 5433 -U postgres -d "${PGDATABASE:-traffic}" -v ON_ERROR_STOP=1 -f "$1"

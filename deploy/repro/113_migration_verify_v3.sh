#!/usr/bin/env bash
# 迁移后校验（68 号 P2-11 的 05_migration_verify.sql），schema 前缀替换后执行
set -euo pipefail
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
DST="${1:-${DST_SCHEMA:-jl_e2e_v3}}"
ROOT="${ROOT:-/mnt/d/work/IdeaProjects/car-monit-api}"
EV="$ROOT/docs/flink/evidence/20261229-v3-schema-e2e"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
SRC="$ROOT/docs/flink/evidence/20261228-identity-v3/scripts/05_migration_verify.sql"
mkdir -p "$EV/results" "$EV/scripts"
sed "s/jl_data01/$DST/g" "$SRC" > "$EV/scripts/05_migration_verify_${DST}.sql"
set +e
psql "$PG" -v ON_ERROR_STOP=1 -f "$EV/scripts/05_migration_verify_${DST}.sql" 2>&1 | tee "$EV/results/05_migration_verify_${DST}.txt"
code=${PIPESTATUS[0]}
echo "psql exit=$code"
exit "$code"

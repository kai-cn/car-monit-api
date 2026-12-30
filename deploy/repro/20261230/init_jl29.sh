#!/usr/bin/env bash
set -euo pipefail
export PGPASSWORD=pg-test-2026
PG="psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
LOG_DIR="${LOG_DIR:-/workspace/.local/logs}"
mkdir -p "$LOG_DIR"
echo '[1] drop/create schema + shim'
$PG -q -c "DROP SCHEMA IF EXISTS jl_data01 CASCADE; CREATE SCHEMA jl_data01;"
$PG -q -f "$ROOT/docs/flink/evidence/20261224-opt2-migration/scripts/00_pg18_compat_shim.sql" >/dev/null
$PG -q -c "DROP DOMAIN IF EXISTS public.tinyint; CREATE DOMAIN public.tinyint AS smallint;" >/dev/null
echo '[2] restore merged 29 legacy export'
$PG -q -f "$ROOT/docs/jl_data01-2026-12-29.sql" >"$LOG_DIR/restore29.log" 2>&1
echo '[3] create empty legacy search_sync_outbox'
$PG -q -c "SET search_path TO jl_data01; CREATE TABLE IF NOT EXISTS search_sync_outbox (
  id bigint NOT NULL, event_id varchar(64) NOT NULL, table_name varchar(64) NOT NULL,
  pk varchar(100) NOT NULL, op varchar(8) NOT NULL, event_time timestamp(6) NOT NULL,
  payload text, schema_version integer NOT NULL DEFAULT 1, status varchar(16) NOT NULL DEFAULT 'PENDING',
  retry_count integer NOT NULL DEFAULT 0, last_error varchar(500), created_at timestamp(6) NOT NULL DEFAULT now(), sent_at timestamp(6)
);" >/dev/null
echo '[4] migrate_opt2 (001-003)'
python3 "$ROOT/deploy/sql/legacy/opt2/migrate_opt2.py" > "$LOG_DIR/migrate_opt2.log" 2>&1
echo '[5] 004 cutover'
$PG -q -f "$ROOT/deploy/sql/legacy/opt2/004_cutover.sql" >"$LOG_DIR/004.log" 2>&1
echo '[6] 009 ODS PK integer'
$PG -q -f "$ROOT/deploy/sql/legacy/opt2/009_ods_pk_integer_id.sql" >"$LOG_DIR/009.log" 2>&1
echo '[7] 10 de-dim'
$PG -q -f "$ROOT/car-monit-flink/deploy/sql/opt2/10-ods-pk-fk.sql" >"$LOG_DIR/010.log" 2>&1
echo '[8] 05-09 identity/trail v3'
for f in 05-identity-v3.sql 06-cid-uuid.sql 07-trail-v3.sql 08-cutover-v3.sql 09-runtime-helpers.sql; do
  echo "  apply $f"
  $PG -q -f "$ROOT/car-monit-flink/deploy/sql/opt2/$f" >>"$LOG_DIR/v3_migrate.log" 2>&1
  if [ "$f" = "07-trail-v3.sql" ]; then
    echo "  backfill_trail_v3(1)"
    $PG -q -Atc "select 'backfill_rows='||jl_data01.backfill_trail_v3(1)" >>"$LOG_DIR/v3_migrate.log" 2>&1
  fi
done
echo '[9] summary'
$PG -Atc "select count(*) from information_schema.tables where table_schema='jl_data01' and table_type='BASE TABLE';"
$PG -Atc "select relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='jl_data01' and relname like 'dim_%';"
echo DONE

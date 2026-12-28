#!/usr/bin/env bash
# 为 trail 造数 A/B 实验准备独立库 traffic_ab（不影响主库 2 亿基线）：
#   - 清空 zdata_trail_fitting、删除全部索引/约束/分区
#   - 重建 2025-08~2026-01 月分区 + default
#   - 按 WAL_MODE 切换 wal_level（minimal 需重启容器生效）
set -euo pipefail
export PGPASSWORD=pg-test-2026
DB="${AB_DB:-traffic_ab}"
WAL="${WAL_MODE:-replica}"
PSQL=(psql -h 127.0.0.1 -p 5433 -U postgres -d "$DB" -v ON_ERROR_STOP=1)
if [ "${SKIP_RESTART:-0}" != "1" ]; then
if [ "$WAL" = "minimal" ]; then
  psql -h 127.0.0.1 -p 5433 -U postgres -d postgres -q -c "ALTER SYSTEM SET wal_level = minimal;" \
    -c "ALTER SYSTEM SET max_wal_senders = 0;" \
    -c "ALTER SYSTEM SET max_wal_size = '64GB';" \
    -c "ALTER SYSTEM SET checkpoint_timeout = '24h';" \
    -c "ALTER SYSTEM SET autovacuum = off;" \
    -c "ALTER SYSTEM SET full_page_writes = off;" \
    -c "ALTER SYSTEM SET wal_compression = 'lz4';"
  docker restart cmt-pg18 >/dev/null
  for i in $(seq 1 60); do psql -h 127.0.0.1 -p 5433 -U postgres -d postgres -Atc "select 1" >/dev/null 2>&1 && break; sleep 1; done
else
  psql -h 127.0.0.1 -p 5433 -U postgres -d postgres -q -c "ALTER SYSTEM SET wal_level = replica;" \
    -c "ALTER SYSTEM SET max_wal_senders = 10;" \
    -c "ALTER SYSTEM SET max_wal_size = '16GB';" \
    -c "ALTER SYSTEM SET checkpoint_timeout = '60min';" \
    -c "ALTER SYSTEM SET autovacuum = off;" \
    -c "ALTER SYSTEM SET full_page_writes = off;" \
    -c "ALTER SYSTEM SET wal_compression = 'lz4';"
  docker restart cmt-pg18 >/dev/null
  for i in $(seq 1 60); do psql -h 127.0.0.1 -p 5433 -U postgres -d postgres -Atc "select 1" >/dev/null 2>&1 && break; sleep 1; done
fi
fi
"${PSQL[@]}" <<'SQL'
TRUNCATE TABLE jl_data01.zdata_trail_fitting;
ALTER TABLE jl_data01.zdata_trail_fitting DROP CONSTRAINT IF EXISTS pk_opt2_trail_fitting;
ALTER TABLE jl_data01.zdata_trail_fitting DROP CONSTRAINT IF EXISTS uq_opt2_trail_fitting_cid_extime;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_cid;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_plate_trgm;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_en_station_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_ex_station_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_class_type_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_en_ex_time;
DO $$
DECLARE r record; m date; v_start date; v_end date;
BEGIN
  FOR r IN SELECT c.relname FROM pg_inherits i JOIN pg_class c ON c.oid=i.inhrelid
           WHERE i.inhparent='jl_data01.zdata_trail_fitting'::regclass
  LOOP
    EXECUTE format('DROP TABLE IF EXISTS jl_data01.%I', r.relname);
  END LOOP;
  FOR m IN SELECT generate_series('2025-08-01'::date, '2026-01-01'::date, interval '1 month')::date
  LOOP
    v_start := date_trunc('month', m)::date;
    v_end   := (v_start + interval '1 month')::date;
    EXECUTE format('CREATE TABLE jl_data01.%I PARTITION OF jl_data01.zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)',
                   'zdata_trail_fitting_p' || to_char(v_start,'YYYYMM'), v_start::text, v_end::text);
  END LOOP;
END $$;
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_pdefault
    PARTITION OF jl_data01.zdata_trail_fitting DEFAULT;
CHECKPOINT;
SQL
"${PSQL[@]}" -tAc "select 'wal_level='||current_setting('wal_level')||' max_wal_size='||current_setting('max_wal_size')||' checkpoint_timeout='||current_setting('checkpoint_timeout');"

#!/usr/bin/env bash
# ============================================================================
# 新 schema 激活/还原（API 与 Sink 的 SQL 硬编码 jl_data01 前缀）
#   on  : jl_data01 -> jl_src_legacy_tmp，jl_e2e_v3 -> jl_data01，
#         并重放 05/06/09 把函数重建到 jl_data01；修正月分区维护函数为 v3 命名
#   off : jl_data01 -> jl_e2e_v3，jl_src_legacy_tmp -> jl_data01，函数重建回 jl_e2e_v3
# 用法：bash deploy/repro/115_activate_v3_schema.sh on|off|status [schema]
# ============================================================================
set -euo pipefail
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
ACTION="${1:-status}"
DST="${2:-${DST_SCHEMA:-jl_e2e_v3}}"
ROOT="${ROOT:-/mnt/d/work/IdeaProjects/car-monit-api}"
DDL="$ROOT/car-monit-flink/deploy/sql/opt2"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
TMP_SCHEMA="jl_src_legacy_tmp"
WORK="${WORK:-/tmp/activate-v3}"
mkdir -p "$WORK"

schemas() { psql "$PG" -Atc "select string_agg(nspname, ',' order by nspname) from pg_namespace where nspname in ('jl_data01','$DST','$TMP_SCHEMA')"; }

# 重建函数：05/06/09（07 在已切读态会新建空 _v3 表，必须跳过）+ v3 命名的月分区维护函数
rebuild_functions() {
  local schema="$1" src="$2"
  for f in 05-identity-v3.sql 06-cid-uuid.sql 09-runtime-helpers.sql; do
    sed "s/jl_data01/$schema/g" "$DDL/$f" > "$WORK/$schema-$f"
    psql "$PG" -q -v ON_ERROR_STOP=1 -f "$WORK/$schema-$f" >/dev/null
  done
  # 05 的 ensure_trail_partition_month 仍按旧分区命名；切读后当前表的分区名是 _v3_pYYYYMM，
  # 这里按 08 切读后的口径重建，避免再次调用时误建同名旧分区（范围重叠报错）
  psql "$PG" -q -v ON_ERROR_STOP=1 <<SQL
CREATE OR REPLACE FUNCTION $schema.ensure_trail_partition_month(p_month date) RETURNS void AS \$f\$
DECLARE
  v_start date := date_trunc('month', p_month)::date;
  v_end   date := (date_trunc('month', p_month) + interval '1 month')::date;
  part_name text := 'zdata_trail_fitting_v3_p' || to_char(v_start, 'YYYYMM');
BEGIN
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = '$schema' AND c.relname = part_name) THEN
    RETURN;
  END IF;
  EXECUTE format('CREATE TABLE $schema.%I PARTITION OF $schema.zdata_trail_fitting FOR VALUES FROM (%L) TO (%L)',
                 part_name, v_start::timestamp, v_end::timestamp);
END;
\$f\$ LANGUAGE plpgsql;
SQL
  echo "[$src] 函数已重建到 $schema"
}

case "$ACTION" in
  on)
    [ "$(schemas)" = "jl_data01,$DST" ] || { echo "当前 schema 状态不符：$(schemas)"; exit 2; }
    psql "$PG" -q -c "ALTER SCHEMA jl_data01 RENAME TO $TMP_SCHEMA" -c "ALTER SCHEMA $DST RENAME TO jl_data01"
    rebuild_functions jl_data01 on
    echo "[on] 已切到新 schema：jl_data01 = 验收库（原 jl_data01 暂存为 $TMP_SCHEMA）"
    ;;
  off)
    [ "$(schemas)" = "jl_data01,$TMP_SCHEMA" ] || { echo "当前 schema 状态不符：$(schemas)"; exit 2; }
    psql "$PG" -q -c "ALTER SCHEMA jl_data01 RENAME TO $DST" -c "ALTER SCHEMA $TMP_SCHEMA RENAME TO jl_data01"
    rebuild_functions "$DST" off
    echo "[off] 已还原：jl_data01 = 旧库，验收库回到 $DST"
    ;;
  *)
    echo "schemas: $(schemas)"
    ;;
esac

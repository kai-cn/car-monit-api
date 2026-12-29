#!/usr/bin/env bash
# 验收 schema 与 legacy schema 互换：
#   API/Backend/Front 的 SQL 里硬编码了 jl_data01 前缀，而 2 亿行 legacy 库仍在 jl_data01
#   （不能原地 ALTER TYPE，见 06-cid-uuid.sql 说明）。实测前把验收库 jl_identity 换名为
#   jl_data01、legacy 库换名为 jl_legacy；实测结束后换回。
# 用法：bash 07_swap_schema.sh swap | unswap | status
set -euo pipefail
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

state=$(psql "$PG" -Atc "select string_agg(nspname, ',' order by nspname) from pg_namespace where nspname in ('jl_identity','jl_data01','jl_legacy')")
case "${1:-status}" in
  swap)
    if [ "$state" = "jl_data01,jl_identity" ]; then
      psql "$PG" -v ON_ERROR_STOP=1 -q -c "ALTER SCHEMA jl_data01 RENAME TO jl_legacy" \
                                    -c "ALTER SCHEMA jl_identity RENAME TO jl_data01"
      # 函数体里的 schema 前缀是文本，重命名不会自动改；重放 05/06/07/09 把函数重建到 jl_data01。
      # 若已切读（存在 zdata_trail_fitting_v1），跳过 07：07 会新建空的 *_v3 表，切读态不需要。
      cutover=$(psql "$PG" -Atc "select to_regclass('jl_data01.zdata_trail_fitting_v1') is not null")
      for f in 05-identity-v3.sql 06-cid-uuid.sql 07-trail-v3.sql 09-runtime-helpers.sql; do
        if [ "$f" = "07-trail-v3.sql" ] && [ "$cutover" = "t" ]; then continue; fi
        psql "$PG" -q -v ON_ERROR_STOP=1 -f "$HERE/../../car-monit-flink/deploy/sql/opt2/$f" >/dev/null
      done
      echo "[swap] jl_identity -> jl_data01, legacy -> jl_legacy（已重建函数）"
    else
      echo "[swap] 当前状态 $state，无需互换"
    fi
    ;;
  unswap)
    if [ "$state" = "jl_data01,jl_legacy" ]; then
      psql "$PG" -v ON_ERROR_STOP=1 -q -c "ALTER SCHEMA jl_data01 RENAME TO jl_identity" \
                                    -c "ALTER SCHEMA jl_legacy RENAME TO jl_data01"
      cutover=$(psql "$PG" -Atc "select to_regclass('jl_identity.zdata_trail_fitting_v1') is not null")
      for f in 05-identity-v3.sql 06-cid-uuid.sql 07-trail-v3.sql 09-runtime-helpers.sql; do
        if [ "$f" = "07-trail-v3.sql" ] && [ "$cutover" = "t" ]; then continue; fi
        sed 's/jl_data01/jl_identity/g' "$HERE/../../car-monit-flink/deploy/sql/opt2/$f" > "/tmp/identity-$f"
        psql "$PG" -q -v ON_ERROR_STOP=1 -f "/tmp/identity-$f" >/dev/null
      done
      echo "[unswap] jl_data01 -> jl_identity, legacy -> jl_data01（已重建函数）"
    else
      echo "[unswap] 当前状态 $state，无需互换"
    fi
    ;;
  *)
    echo "schemas: $state"
    ;;
esac

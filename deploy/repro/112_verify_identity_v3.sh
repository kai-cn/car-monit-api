#!/usr/bin/env bash
# ============================================================================
# 新 schema 标识契约校验：pointUuid 命中矩阵 / cid 公式 / 8 态覆盖 / 版本列基线
# 复用 68 号验收脚本（03_verify_identity.sql），schema 前缀替换为新 schema
# 用法：bash deploy/repro/112_verify_identity_v3.sh [schema]
# ============================================================================
set -euo pipefail
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
DST="${1:-${DST_SCHEMA:-jl_e2e_v3}}"
ROOT="${ROOT:-/mnt/d/work/IdeaProjects/car-monit-api}"
EV="$ROOT/docs/flink/evidence/20261229-v3-schema-e2e"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
SQL_SRC="$ROOT/docs/flink/evidence/20261228-identity-v3/scripts/03_verify_identity.sql"
OUT="$EV/results/03_identity_matrix_${DST}.txt"
mkdir -p "$EV/results" "$EV/scripts" "$EV/logs"

sed "s/jl_identity/$DST/g" "$SQL_SRC" > "$EV/scripts/03_verify_identity_${DST}.sql"

{
  echo "== 标识契约矩阵（schema=$DST） $(date -Iseconds) =="
  psql "$PG" -At -F'|' -f "$EV/scripts/03_verify_identity_${DST}.sql"
  echo "== 8 态覆盖（按 stateType 统计轨迹点数） =="
  psql "$PG" -At -F'|' -c "
    WITH tp AS (
      SELECT (p->>'stateType') st
      FROM $DST.zdata_trail_fitting t,
           LATERAL jsonb_array_elements($DST.opt2_trailpoints_json(t.trailpoints_bin, t.plate)::jsonb) p
    )
    SELECT st, count(*) FROM tp GROUP BY st ORDER BY 1"
  echo "== codec 版本分布（byte0） =="
  psql "$PG" -At -F'|' -c "SELECT get_byte(trailpoints_bin,0) ver, count(*) FROM $DST.zdata_trail_fitting GROUP BY 1 ORDER BY 1"
  echo "== cid 与 16 字节 md5 一致性（uuid 列 → 32hex 等于 encode(md5) 形态检查） =="
  psql "$PG" -At -F'|' -c "SELECT count(*) total, count(*) FILTER (WHERE length(replace(cid::text,'-',''))=32) hex32 FROM $DST.zdata_trail_fitting"
} 2>&1 | tee "$OUT"

echo "已输出 $OUT"

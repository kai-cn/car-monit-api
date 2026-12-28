#!/usr/bin/env bash
# 2026-12-27 opt2 trail_fitting（zdata_trail_fitting）2 亿行造数：
#   - 只造 trail 一张表（--tables=trail --seed-trails=true），snapshot/fee/fee_ext 不动
#   - 造数期间：关闭 autovacuum / full_page_writes，删除全部非 PK 索引与唯一约束（COPY 提速）
#   - trail 按月分区（2025-08 ~ 2025-12 五个自然月 + default），与 56 号改造一致
#   - 造数后按 91_trail_postload.sql 逐棵重建索引（分别计时）+ ANALYZE + VACUUM (ANALYZE)
#   - 断点续跑：RESUME=1 跳过清空/删分区，带 --resume=true 只补剩余行数
# 注意：会清空 zdata_trail_fitting 旧数据！
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SIM_JAR="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261227-opt2-200m-trail-perf/run}"
ROWS="${ROWS:-200000000}"
THREADS="${THREADS:-8}"
COMMIT_ROWS="${COMMIT_ROWS:-20000}"
RESUME="${RESUME:-0}"
export PGPASSWORD=pg-test-2026
PSQL=(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1)
mkdir -p "$OUT"/{logs,scripts,exports}
cp "$0" "$OUT/scripts/" 2>/dev/null || true

echo "[$(date '+%F %T')] 1/6 关闭 autovacuum / full_page_writes"
"${PSQL[@]}" -q -c "ALTER SYSTEM SET autovacuum = off;"
"${PSQL[@]}" -q -c "ALTER SYSTEM SET full_page_writes = off;"
"${PSQL[@]}" -q -c "ALTER SYSTEM SET wal_compression = 'lz4';"
"${PSQL[@]}" -q -c "SELECT pg_reload_conf();" >/dev/null

if [ "$RESUME" != "1" ]; then
  echo "[$(date '+%F %T')] 2/6 清空 trail + 删索引/约束 + 重建月分区"
  "${PSQL[@]}" <<'SQL'
TRUNCATE TABLE jl_data01.zdata_trail_fitting;
ALTER TABLE jl_data01.zdata_trail_fitting DROP CONSTRAINT IF EXISTS pk_opt2_trail_fitting;
ALTER TABLE jl_data01.zdata_trail_fitting DROP CONSTRAINT IF EXISTS uq_opt2_trail_fitting_cid_extime;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_cid;
DROP INDEX IF EXISTS jl_data01.ix_opt2_trail_fitting_plate_trgm;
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
SQL
fi

echo "[$(date '+%F %T')] 3/6 批量造数 trail=$ROWS threads=$THREADS commit-rows=$COMMIT_ROWS resume=$RESUME"
(cd "$ROOT/car-monit-flink" && JAVA_HOME=/root/.sdkman/candidates/java/21.0.13.1.2-amzn \
  /usr/bin/time -v /root/.sdkman/candidates/java/21.0.13.1.2-amzn/bin/java -Xmx2g \
  -jar "$SIM_JAR" \
  --mode=bulk --opt2=true --tables=trail --seed-trails=true \
  --table-rows="trail=$ROWS" --rows="$ROWS" \
  --days=90 --end=2025-11-30T15:59:59Z \
  --threads="$THREADS" --vehicle-pool=200000 --copy-format=binary --commit-rows="$COMMIT_ROWS" --skip-analyze=true \
  --resume="$([ "$RESUME" = "1" ] && echo true || echo false)" \
  --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user=postgres --jdbc-password=pg-test-2026 \
  --schema=jl_data01) 2>&1 | tee "$OUT/logs/generate-200m-trail-simulator.log"

echo "[$(date '+%F %T')] 4/6 重建索引（逐棵计时）"
"${PSQL[@]}" -f "$ROOT/deploy/repro/91_trail_postload.sql" 2>&1 | tee "$OUT/logs/postload-indexes.log"

echo "[$(date '+%F %T')] 5/6 VACUUM (ANALYZE) trail"
PGOPTIONS='-c maintenance_work_mem=2GB' "${PSQL[@]}" -c "VACUUM (ANALYZE) jl_data01.zdata_trail_fitting;" \
  2>&1 | tee "$OUT/logs/vacuum-analyze.log"

echo "[$(date '+%F %T')] 6/6 恢复参数 + 汇总"
"${PSQL[@]}" -q -c "ALTER SYSTEM SET autovacuum = on;"
"${PSQL[@]}" -q -c "ALTER SYSTEM SET full_page_writes = on;"
"${PSQL[@]}" -q -c "SELECT pg_reload_conf();" >/dev/null

"${PSQL[@]}" -tAc "select 'trail', count(*) from jl_data01.zdata_trail_fitting;" | tee "$OUT/logs/row-counts.txt"
# 分区表父表本身 0 字节，体积必须对 leaf 分区求和
"${PSQL[@]}" -c "
select 'trail' t,
       pg_size_pretty(sum(pg_relation_size(relid))) heap,
       pg_size_pretty(sum(pg_indexes_size(relid))) idx,
       pg_size_pretty(sum(pg_total_relation_size(relid))) total,
       count(*) partitions
from pg_partition_tree('jl_data01.zdata_trail_fitting') where isleaf;" \
  | tee "$OUT/logs/table-sizes.txt"
"${PSQL[@]}" -c "
select substring(c.relname from 'zdata_trail_fitting_p[0-9]+_(.*)') as idx_kind,
       count(*) parts, pg_size_pretty(sum(pg_relation_size(c.oid))) total_sz
from pg_class c join pg_index i on i.indexrelid=c.oid
where i.indrelid in (select relid from pg_partition_tree('jl_data01.zdata_trail_fitting') where isleaf)
  and c.relkind='i'
group by 1 order by sum(pg_relation_size(c.oid)) desc;" | tee "$OUT/logs/index-sizes.txt"
df -h /workspace | tee "$OUT/logs/disk-after.txt"

echo "[90_rebuild_optimized_200m_trail] DONE $(date '+%F %T')"

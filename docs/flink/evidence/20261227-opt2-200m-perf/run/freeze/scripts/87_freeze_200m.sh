#!/usr/bin/env bash
# 2026-12-27 极限优化：2 亿 fee + 2 亿 fee_ext 的 COPY FREEZE 零 WAL 全量重建
#
# 相比 83_rebuild_optimized_200m.sh（旧基线：64.7k 行/s、索引 611s、VACUUM 1067s、WAL ~160GB）：
#   - 代码层：批量热路径零 Map 分配（Opt2OdsMapper.mapFeeFields / Opt2ExtFiller.fillInto / Payload 复用）
#   - 数据库层：opt2 启用 COPY FREEZE + wal_level=minimal，单事务整表装载，零 WAL、页级 all-visible（免 VACUUM）
#   - 索引：COPY 后建 3 条二级索引（同一 relfilenode 未经历 checkpoint，仍零 WAL）
# 注意：会清空 jl_data01 的 fee / fee_ext 旧数据并使用单事务装载，崩溃即整表重跑，仅适合可重跑基准数据。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SIM_JAR="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261227-opt2-200m-perf/run/freeze}"
ROWS="${ROWS:-200000000}"
export PGPASSWORD=pg-test-2026
mkdir -p "$OUT"/logs "$OUT/scripts"
cp "$0" "$OUT/scripts/"

psql() { command psql -h 127.0.0.1 -p 5433 -U postgres -d traffic "$@"; }

echo "=== [1/7] 设置极限装载参数 ==="
psql -q -c "ALTER SYSTEM SET wal_level = minimal;" \
      -c "ALTER SYSTEM SET max_wal_senders = 0;" \
      -c "ALTER SYSTEM SET autovacuum = off;" \
      -c "ALTER SYSTEM SET full_page_writes = off;" \
      -c "ALTER SYSTEM SET checkpoint_timeout = '24h';" \
      -c "ALTER SYSTEM SET max_wal_size = '64GB';" \
      -c "ALTER SYSTEM SET maintenance_work_mem = '1GB';" \
      -c "ALTER SYSTEM SET max_parallel_maintenance_workers = 4;"
docker restart cmt-pg18 >/dev/null
for i in $(seq 1 40); do psql -tAc 'select 1' >/dev/null 2>&1 && break; sleep 1; done
psql -tAc "select 'wal_level='||current_setting('wal_level');"

echo "=== [2/7] 清理 jl_verify 与旧表数据/二级索引 ==="
psql -q -c "DROP SCHEMA IF EXISTS jl_verify CASCADE;" || true
psql -q -c "
TRUNCATE TABLE jl_data01.ods_lwzxsfsj_fee_records_01,
               jl_data01.ods_lwzxsfsj_fee_records_01_ext;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_gantry_time;
CHECKPOINT;
"
df -h /workspace | tee "$OUT/logs/disk-before.txt"

WAL0=$(psql -tAc "select wal_bytes from pg_stat_wal")
T0=$(date +%s)

echo "=== [3/7] COPY FREEZE 装载 $ROWS 对 ==="
(cd "$ROOT/car-monit-flink" && env JAVA_HOME=/opt/jdks/jdk21 /opt/jdks/jdk21/bin/java -Xmx2g -jar "$SIM_JAR" \
  --mode=bulk --opt2=true --tables=fee \
  --table-rows="fee=$ROWS" --rows="$ROWS" \
  --days=90 --end=2025-11-30T15:59:59Z \
  --threads=1 --vehicle-pool=200000 \
  --copy-format=binary --commit-rows=0 --skip-analyze=true --freeze=true \
  --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user=postgres --jdbc-password=pg-test-2026 \
  --schema=jl_data01) 2>&1 | tee "$OUT/logs/generate-freeze.log"
T1=$(date +%s)
echo "load_elapsed=$((T1-T0))s"
psql -tAc "select 'LOAD_WAL_MB='||round((wal_bytes-$WAL0)/1048576.0,1) from pg_stat_wal" | tee "$OUT/logs/load-wal.txt"

echo "=== [4/7] 重建 3 条二级索引 ==="
psql -v ON_ERROR_STOP=1 <<'SQL' 2>&1 | tee "$OUT/logs/postload-indexes.log"
SET maintenance_work_mem = '1GB';
\timing on
CREATE INDEX ix_opt2_flow_fee_time
    ON jl_data01.ods_lwzxsfsj_fee_records_01 (transtime);
CREATE INDEX ix_opt2_flow_fee_plate_time
    ON jl_data01.ods_lwzxsfsj_fee_records_01 (plate, transtime);
CREATE INDEX ix_opt2_flow_fee_gantry_time
    ON jl_data01.ods_lwzxsfsj_fee_records_01 (gantry_id, transtime)
    INCLUDE (plate_color, trade_type, trans_type, vehicle_class, vehicle_type);
SQL
T2=$(date +%s)
echo "index_elapsed=$((T2-T1))s"

echo "=== [5/7] ANALYZE（免 VACUUM：COPY FREEZE 已置 all-visible） ==="
psql -v ON_ERROR_STOP=1 <<'SQL' 2>&1 | tee "$OUT/logs/analyze.log"
\timing on
ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01;
ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01_ext;
SQL
T3=$(date +%s)
echo "analyze_elapsed=$((T3-T2))s total_elapsed=$((T3-T0))s"
psql -tAc "select 'TOTAL_WAL_MB='||round((wal_bytes-$WAL0)/1048576.0,1) from pg_stat_wal" | tee "$OUT/logs/total-wal.txt"

echo "=== [6/7] 恢复常规参数 ==="
psql -q -c "ALTER SYSTEM SET wal_level = replica;" \
      -c "ALTER SYSTEM SET max_wal_senders = 10;" \
      -c "ALTER SYSTEM SET autovacuum = on;" \
      -c "ALTER SYSTEM SET full_page_writes = on;" \
      -c "ALTER SYSTEM SET checkpoint_timeout = '60min';" \
      -c "ALTER SYSTEM SET max_wal_size = '16GB';"
docker restart cmt-pg18 >/dev/null
for i in $(seq 1 40); do psql -tAc 'select 1' >/dev/null 2>&1 && break; sleep 1; done

echo "=== [7/7] 规模与空间汇总 ==="
psql -c "
select 'fee' t, pg_size_pretty(pg_relation_size('jl_data01.ods_lwzxsfsj_fee_records_01')) heap,
       pg_size_pretty(pg_indexes_size('jl_data01.ods_lwzxsfsj_fee_records_01')) idx,
       pg_size_pretty(pg_total_relation_size('jl_data01.ods_lwzxsfsj_fee_records_01')) total
union all
select 'fee_ext', pg_size_pretty(pg_relation_size('jl_data01.ods_lwzxsfsj_fee_records_01_ext')),
       pg_size_pretty(pg_indexes_size('jl_data01.ods_lwzxsfsj_fee_records_01_ext')),
       pg_size_pretty(pg_total_relation_size('jl_data01.ods_lwzxsfsj_fee_records_01_ext'));
select c.relname, c.relpages, c.relallvisible, round(c.relallvisible*100.0/nullif(c.relpages,0),2) pct_visible
from pg_class c where c.oid in (
  'jl_data01.ods_lwzxsfsj_fee_records_01'::regclass,
  'jl_data01.ods_lwzxsfsj_fee_records_01_ext'::regclass);
" | tee "$OUT/logs/table-sizes.txt"
df -h /workspace | tee "$OUT/logs/disk-after.txt"
echo "[87_freeze_200m] DONE"

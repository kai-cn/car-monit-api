#!/usr/bin/env bash
# 2026-12-28 本轮实测：feerecords / fee_ext 各 1 亿行（COPY FREEZE + wal_level=minimal 零 WAL 单事务装载）
# 适配：本沙箱 4 vCPU / 8GiB 内存上限（PG 容器 --memory=6g, shared_buffers 2GB）
# 输出：$OUT（默认 /workspace/evidence/20261228-1e8-fullchain/100m）
set -euo pipefail
API_ROOT="${API_ROOT:-/workspace/car-monit-api}"
SIM_JAR="$API_ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
JAVA="${JAVA:-/usr/lib/jvm/java-21-openjdk-amd64/bin/java}"
OUT="${OUT:-/workspace/evidence/20261228-1e8-fullchain/100m}"
ROWS="${ROWS:-100000000}"
export PGPASSWORD=pg-test-2026
mkdir -p "$OUT/logs" "$OUT/scripts"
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
for i in $(seq 1 60); do psql -tAc 'select 1' >/dev/null 2>&1 && break; sleep 1; done
psql -tAc "select 'wal_level='||current_setting('wal_level')||' max_wal_senders='||current_setting('max_wal_senders')" | tee "$OUT/logs/pg-settings.txt"

echo "=== [2/7] 清空 fee / fee_ext 并删二级索引 ==="
psql -q -c "
TRUNCATE TABLE jl_data01.ods_lwzxsfsj_fee_records_01,
               jl_data01.ods_lwzxsfsj_fee_records_01_ext;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_gantry_time;
CHECKPOINT;
"
df -h /workspace | tee "$OUT/logs/disk-before.txt"
WAL0=$(psql -tAc "select coalesce(wal_bytes,0) from pg_stat_wal")
T0=$(date +%s)
echo "start_ts=$(date -Iseconds)" | tee "$OUT/logs/timeline.txt"

echo "=== [3/7] COPY FREEZE 装载 $ROWS 对（fee + fee_ext） ==="
(cd "$API_ROOT/car-monit-flink" && "$JAVA" -Xmx2g -jar "$SIM_JAR" \
  --mode=bulk --opt2=true --tables=fee \
  --table-rows="fee=$ROWS" --rows="$ROWS" \
  --days=90 --end=2025-11-30T15:59:59Z \
  --threads=1 --vehicle-pool=200000 \
  --copy-format=binary --commit-rows=0 --skip-analyze=true --freeze=true \
  --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user=postgres --jdbc-password=pg-test-2026 \
  --schema=jl_data01) > "$OUT/logs/generate-freeze.log" 2>&1
cat "$OUT/logs/generate-freeze.log"
T1=$(date +%s)
echo "load_rows=$(psql -tAc 'select count(*) from jl_data01.ods_lwzxsfsj_fee_records_01') load_elapsed=$((T1-T0))s" | tee -a "$OUT/logs/timeline.txt"
psql -tAc "select 'ext_rows='||count(*) from jl_data01.ods_lwzxsfsj_fee_records_01_ext" | tee -a "$OUT/logs/timeline.txt"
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
echo "index_elapsed=$((T2-T1))s" | tee -a "$OUT/logs/timeline.txt"

echo "=== [5/7] ANALYZE ==="
psql -v ON_ERROR_STOP=1 <<'SQL' 2>&1 | tee "$OUT/logs/analyze.log"
\timing on
ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01;
ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01_ext;
SQL
T3=$(date +%s)
echo "analyze_elapsed=$((T3-T2))s total_elapsed=$((T3-T0))s" | tee -a "$OUT/logs/timeline.txt"
psql -tAc "select 'TOTAL_WAL_MB='||round((wal_bytes-$WAL0)/1048576.0,1) from pg_stat_wal" | tee "$OUT/logs/total-wal.txt"

echo "=== [6/7] 恢复常规参数 ==="
psql -q -c "ALTER SYSTEM SET wal_level = replica;" \
      -c "ALTER SYSTEM SET max_wal_senders = 10;" \
      -c "ALTER SYSTEM SET autovacuum = on;" \
      -c "ALTER SYSTEM SET full_page_writes = on;" \
      -c "ALTER SYSTEM SET checkpoint_timeout = '60min';" \
      -c "ALTER SYSTEM SET max_wal_size = '16GB';"
docker restart cmt-pg18 >/dev/null
for i in $(seq 1 60); do psql -tAc 'select 1' >/dev/null 2>&1 && break; sleep 1; done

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
echo "[88_freeze_100m] DONE"

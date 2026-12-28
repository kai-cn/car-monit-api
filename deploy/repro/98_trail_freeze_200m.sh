#!/usr/bin/env bash
# 2026-12-28 极限优化：zdata_trail_fitting 2 亿行分区 leaf COPY FREEZE 零 WAL 装载 + 分区并行索引构建
#
# 相比 90_rebuild_optimized_200m_trail.sh（59 号文档基线：123.4k 行/s、btree 1729s、GIN 1261s、VACUUM 702s）：
#   - PG18 不支持对分区父表 COPY FREEZE，改为按 extime 路由到 leaf 分区，逐分区单事务 TRUNCATE + COPY FREEZE
#   - wal_level=minimal + max_wal_size=64GB + checkpoint_timeout=24h + commit_rows=0，消除分批 checkpoint 与 WAL
#   - 页级 all-visible ≈ 100%，免全量 VACUUM（仅 ANALYZE）
#   - CREATE INDEX 改为逐 leaf 分区并发构建，再由父表同定义 CREATE INDEX 挂载子索引（CPU 并行 3 路，内存可控）
# 注意：会清空主库 jl_data01.zdata_trail_fitting 旧数据；仅用于可重跑基准环境。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SIM="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261228-trail-perf-v2/run}"
ROWS="${ROWS:-200000000}"
THREADS="${THREADS:-8}"
FLUSH="${COPY_FLUSH_BYTES:-}"
IDX_CONC="${IDX_CONCURRENCY:-3}"
IDX_MEM="${IDX_MEM:-512MB}"
export PGPASSWORD=pg-test-2026
mkdir -p "$OUT"/{logs,scripts,indexes}
cp "$0" "$OUT/scripts/"

psql_t() { psql -h 127.0.0.1 -p 5433 -U postgres -d traffic "$@"; }

echo "=== [1/6] 环境检查与主表清空/分区重建 ==="
psql_t -tAc "select 'PG='||current_setting('wal_level')||' '||current_setting('max_wal_size')||' '||current_setting('checkpoint_timeout');"
psql_t -v ON_ERROR_STOP=1 <<'SQL' > "$OUT/logs/prepare-main.log" 2>&1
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
df -h /workspace > "$OUT/logs/disk-before.txt"
WAL0=$(psql_t -tAc "select wal_bytes from pg_stat_wal")
T0=$(date +%s)

echo "=== [2/6] 分区 leaf COPY FREEZE 装载 $ROWS 行 threads=$THREADS ==="
FLUSH_ARG=()
if [ -n "$FLUSH" ]; then FLUSH_ARG+=(--copy-flush-bytes="$FLUSH"); fi
(cd "$ROOT/car-monit-flink" && /usr/bin/time -v "/opt/jdks/jdk21/bin/java" -Xmx2g \
  -jar "$SIM" \
  --mode=bulk --opt2=true --tables=trail --seed-trails=true \
  --table-rows="trail=$ROWS" --rows="$ROWS" \
  --days=90 --end=2025-11-30T15:59:59Z \
  --threads="$THREADS" --vehicle-pool=200000 --copy-format=binary --skip-analyze=true \
  --commit-rows=0 --freeze=true --freeze-pipeline=true --trail-partition-freeze=true \
  "${FLUSH_ARG[@]}" \
  --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user=postgres --jdbc-password=pg-test-2026 \
  --schema=jl_data01) 2>&1 | tee "$OUT/logs/generate-200m-freeze.log"
T1=$(date +%s)
psql_t -tAc "select 'LOAD_WAL_MB='||round((wal_bytes-$WAL0)/1048576.0,2) from pg_stat_wal" | tee "$OUT/logs/load-wal.txt"
echo "load_elapsed_s=$((T1-T0))" | tee "$OUT/logs/load-elapsed.txt"

echo "=== [3/6] 分区并行建基础索引 + ANALYZE ==="
IDX="$ROOT/deploy/repro/97_trail_parallel_indexes.py"
# 分区表不支持 ALTER TABLE ... ADD CONSTRAINT ... USING INDEX；但先并行建好各 leaf 唯一索引，
# 再 ADD CONSTRAINT PRIMARY KEY (...) 时 PG 会直接复用子索引（实测 20M 仅 10.6s 元数据操作）。
python3 "$IDX" --out-dir "$OUT/indexes" --tag pk --index-name pk_opt2_trail_fitting \
  --definition '(big_id, extime) UNIQUE' --concurrency "$IDX_CONC" --mem "$IDX_MEM" --workers 1 --skip-attach \
  | tee "$OUT/logs/idx-pk.log"
psql_t -v ON_ERROR_STOP=1 -c "\\timing on" -c "ALTER TABLE jl_data01.zdata_trail_fitting ADD CONSTRAINT pk_opt2_trail_fitting PRIMARY KEY (big_id, extime);" \
  2>&1 | tee "$OUT/logs/idx-pk-constraint.log"

python3 "$IDX" --out-dir "$OUT/indexes" --tag time --index-name ix_opt2_trail_fitting_time \
  --definition '(extime)' --concurrency "$IDX_CONC" --mem "$IDX_MEM" --workers 1 | tee "$OUT/logs/idx-time.log"
python3 "$IDX" --out-dir "$OUT/indexes" --tag plate_time --index-name ix_opt2_trail_fitting_plate_time \
  --definition '(plate, extime)' --concurrency "$IDX_CONC" --mem "$IDX_MEM" --workers 1 | tee "$OUT/logs/idx-plate-time.log"
python3 "$IDX" --out-dir "$OUT/indexes" --tag cid --index-name ix_opt2_trail_fitting_cid \
  --definition '(cid)' --concurrency "$IDX_CONC" --mem "$IDX_MEM" --workers 1 | tee "$OUT/logs/idx-cid.log"
python3 "$IDX" --out-dir "$OUT/indexes" --tag cid_extime --index-name uq_opt2_trail_fitting_cid_extime \
  --definition '(cid, extime) UNIQUE' --concurrency "$IDX_CONC" --mem "$IDX_MEM" --workers 1 --skip-attach \
  | tee "$OUT/logs/idx-cid-extime.log"
psql_t -v ON_ERROR_STOP=1 -c "\\timing on" -c "ALTER TABLE jl_data01.zdata_trail_fitting ADD CONSTRAINT uq_opt2_trail_fitting_cid_extime UNIQUE (cid, extime);" \
  2>&1 | tee "$OUT/logs/idx-uq-constraint.log"

echo "=== [4/6] 分区并行建 trgm GIN（单分区单 worker，3 分区并发） ==="
python3 "$IDX" --out-dir "$OUT/indexes" --tag trgm --index-name ix_opt2_trail_fitting_plate_trgm \
  --definition 'USING gin (plate gin_trgm_ops)' --concurrency "$IDX_CONC" --mem "$IDX_MEM" --workers 0 \
  | tee "$OUT/logs/idx-trgm.log"

echo "=== [5/6] 分区并行建查询调优索引 + ANALYZE（免 VACUUM） ==="
python3 "$IDX" --out-dir "$OUT/indexes" --tag ex_station --index-name ix_opt2_trail_fitting_ex_station_time \
  --definition '(ex_station_id, extime)' --concurrency "$IDX_CONC" --mem "$IDX_MEM" --workers 1 | tee "$OUT/logs/idx-ex-station.log"
python3 "$IDX" --out-dir "$OUT/indexes" --tag class_type --index-name ix_opt2_trail_fitting_class_type_time \
  --definition '(en_vehicle_class, en_vehicle_type, extime)' --concurrency "$IDX_CONC" --mem "$IDX_MEM" --workers 1 | tee "$OUT/logs/idx-class-type.log"
python3 "$IDX" --out-dir "$OUT/indexes" --tag en_ex --index-name ix_opt2_trail_fitting_en_ex_time \
  --definition '(en_station_id, ex_station_id, extime)' --concurrency "$IDX_CONC" --mem "$IDX_MEM" --workers 1 | tee "$OUT/logs/idx-en-ex.log"
psql_t -v ON_ERROR_STOP=1 <<'SQL' 2>&1 | tee "$OUT/logs/analyze.log"
\timing on
CREATE INDEX IF NOT EXISTS ix_zdata_location_dict_standard_code
    ON jl_data01.zdata_location_dict (standard_code);
ANALYZE jl_data01.zdata_trail_fitting;
ANALYZE jl_data01.zdata_location_dict;
SQL
T2=$(date +%s)
echo "index_elapsed_s=$((T2-T1)) total_elapsed_s=$((T2-T0))" | tee "$OUT/logs/total-elapsed.txt"
psql_t -tAc "select 'TOTAL_WAL_MB='||round((wal_bytes-$WAL0)/1048576.0,2) from pg_stat_wal" | tee "$OUT/logs/total-wal.txt"

echo "=== [6/6] 体积、可见率与行数汇总 ==="
psql_t -c "
select 'trail' t, pg_size_pretty(sum(pg_relation_size(relid))) heap,
       pg_size_pretty(sum(pg_indexes_size(relid))) idx,
       pg_size_pretty(sum(pg_total_relation_size(relid))) total,
       count(*) partitions
from pg_partition_tree('jl_data01.zdata_trail_fitting') where isleaf;
select c.relname, c.relpages, c.relallvisible,
       round(c.relallvisible*100.0/nullif(c.relpages,0),2) pct_visible
from pg_class c join pg_inherits i on i.inhrelid=c.oid
where i.inhparent='jl_data01.zdata_trail_fitting'::regclass order by 1;
select 'trail_rows='||count(*) from jl_data01.zdata_trail_fitting;
" | tee "$OUT/logs/summary.txt"
df -h /workspace | tee "$OUT/logs/disk-after.txt"
echo "[98_trail_freeze_200m] DONE $(date '+%F %T')"

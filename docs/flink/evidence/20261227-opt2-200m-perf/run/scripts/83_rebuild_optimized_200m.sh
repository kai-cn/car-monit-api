#!/usr/bin/env bash
# 2026-12-27 opt2 feerecords 2 亿造数（fee + fee_ext 1:1）：
#   - 磁盘 246GB 可用：2M 校准 845B/行 -> 2.5 亿约 211~219GB 本体 + 索引临时空间/WAL
#     峰值逼近 240~250GB，存在写满风险；按约定控制到 2 亿（本体约 169~175GB）。
#   - 造数期间关闭 autovacuum、删除 fee 非 PK 二级索引（COPY 提速）
#   - 造数后按 65_opt2_25m_postload.sql 重建索引 + 全量 VACUUM (ANALYZE) 修复 visibility map
# 注意：会清空 fee / fee_ext 旧数据！
# 实测（2026-12-27，4 vCPU / 8GB 沙箱，仅保留 PG + 模拟器）：
#   - 2 亿对（fee+fee_ext 共 4 亿行）数据本体：fee 29GB + 索引 23GB = 52GB；fee_ext 102GB + 5.6GB = 108GB
#   - 造数吞吐约 65k 行/s（fee 单表约 33k 行/s，8 线程）；索引并行重建 3 条合计约 10.2 分钟
#   - 断点续跑：若中途中断（如沙箱重启），已提交数据保留，用 RESUME=1 跳过清空/删索引，仅追加剩余行数：
#       RESUME=1 bash deploy/repro/83_rebuild_optimized_200m.sh
#     续跑日志见 docs/flink/evidence/20261227-opt2-200m-perf/run/logs/generate-200m-resume.log
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SIM_JAR="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261227-opt2-200m-perf/run}"
ROWS="${ROWS:-200000000}"
export PGPASSWORD=pg-test-2026
mkdir -p "$OUT"/{logs,scripts,exports}

cp "$0" "$OUT/scripts/" 2>/dev/null || true

# 1. 清空旧数据、删除 fee 非 PK 二级索引（续跑时跳过；保留 PK 以便追加，重建 2 亿 PK 比增量维护更慢）
RESUME="${RESUME:-0}"
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 \
  -c "ALTER SYSTEM SET autovacuum = off;" >/dev/null
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 \
  -c "ALTER SYSTEM SET full_page_writes = off;" >/dev/null
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -q -c "SELECT pg_reload_conf();" >/dev/null
if [ "$RESUME" != "1" ]; then
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 <<'SQL'
TRUNCATE TABLE jl_data01.ods_lwzxsfsj_fee_records_01,
               jl_data01.ods_lwzxsfsj_fee_records_01_ext;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_gantry_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_time;
SQL
fi

# 2. 批量造数（fee + fee_ext 自动 1:1，二进制 COPY，200M 行）
(cd "$ROOT/car-monit-flink" && JAVA_HOME=/opt/jdks/jdk21 /opt/jdks/jdk21/bin/java -Xmx2g \
  -jar "$SIM_JAR" \
  --mode=bulk --opt2=true --tables=fee \
  --table-rows="fee=$ROWS" --rows="$ROWS" \
  --days=90 --end=2025-11-30T15:59:59Z \
  --threads=8 --vehicle-pool=200000 --copy-format=binary --commit-rows=200000 --skip-analyze=true \
  --resume="$([ "$RESUME" = "1" ] && echo true || echo false)" \
  --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user=postgres --jdbc-password=pg-test-2026 \
  --schema=jl_data01) 2>&1 | tee "$OUT/logs/generate-200m-simulator.log"

# 3. 重建索引
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -f "$ROOT/deploy/repro/65_opt2_25m_postload.sql" \
  2>&1 | tee "$OUT/logs/postload-indexes.log"

# 4. 全量 VACUUM (ANALYZE)：修复 fee/fee_ext visibility map
for tbl in ods_lwzxsfsj_fee_records_01 ods_lwzxsfsj_fee_records_01_ext; do
  echo "=== VACUUM (ANALYZE) $tbl ==="
  PGOPTIONS='-c maintenance_work_mem=1GB' psql -h 127.0.0.1 -p 5433 -U postgres -d traffic \
    -v ON_ERROR_STOP=1 -c "VACUUM (ANALYZE) jl_data01.$tbl;"
done 2>&1 | tee "$OUT/logs/vacuum-analyze.log"

# 5. 恢复 autovacuum / full_page_writes（逐条 -c，ALTER SYSTEM 不能在事务块内）
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -q -c "ALTER SYSTEM SET autovacuum = on;"
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -q -c "ALTER SYSTEM SET full_page_writes = on;"
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -q -c "SELECT pg_reload_conf();" >/dev/null

# 6. 规模与空间汇总
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -tAc "
select 'fee', count(*) from jl_data01.ods_lwzxsfsj_fee_records_01
union all select 'fee_ext', count(*) from jl_data01.ods_lwzxsfsj_fee_records_01_ext;" \
  | tee "$OUT/logs/row-counts.txt"
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -c "
select 'fee' t, pg_size_pretty(pg_relation_size('jl_data01.ods_lwzxsfsj_fee_records_01')) heap,
       pg_size_pretty(pg_indexes_size('jl_data01.ods_lwzxsfsj_fee_records_01')) idx,
       pg_size_pretty(pg_total_relation_size('jl_data01.ods_lwzxsfsj_fee_records_01')) total
union all
select 'fee_ext', pg_size_pretty(pg_relation_size('jl_data01.ods_lwzxsfsj_fee_records_01_ext')),
       pg_size_pretty(pg_indexes_size('jl_data01.ods_lwzxsfsj_fee_records_01_ext')),
       pg_size_pretty(pg_total_relation_size('jl_data01.ods_lwzxsfsj_fee_records_01_ext'));" \
  | tee "$OUT/logs/table-sizes.txt"
df -h /workspace | tee "$OUT/logs/disk-after.txt"

echo "[83_rebuild_optimized_200m] DONE"

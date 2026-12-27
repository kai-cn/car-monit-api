#!/usr/bin/env bash
# 2026-12-26 优化改造后 5000 万三表（+fee_ext）重建：
#   - trail_fitting 改为按月分区（4 个业务月分区 + default）
#   - 所有 uuid 列使用 UUIDv7（模拟器 EventFactory / Opt2OdsMapper / 轨迹点 uuid）
#   - 造数后重建索引 + VACUUM (ANALYZE) 修复 fee/fee_ext visibility map
# 注意：会清空 snapshot / fee / fee_ext / trail 四表旧数据！
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SIM_JAR="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261227-opt2-25m50m-perf/optimized-50m}"
export PGPASSWORD=pg-test-2026
mkdir -p "$OUT"/{logs,scripts,screenshots,exports}

# 0. 构建最新模拟器（含 UUIDv7 + 月分区维护）
(cd "$ROOT/car-monit-flink" && JAVA_HOME=/opt/jdks/jdk21 PATH=/opt/jdks/jdk21/bin:$PATH \
  mvn -q -pl flink-trail-common,flink-trail-simulator -am package -DskipTests) \
  >"$OUT/logs/build-simulator.log" 2>&1

# 1. 清空旧数据、删除非 PK 二级索引与唯一约束、重建月分区
#    造数期间关闭 autovacuum：实测 COPY 期间 autovacuum 会与 WAL/IO 竞争（吞吐 36k -> 100k+ 行/s）
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 \
  -c "ALTER SYSTEM SET autovacuum = off;" -c "SELECT pg_reload_conf();" >/dev/null
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 <<'SQL' 
TRUNCATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode,
               jl_data01.ods_lwzxsfsj_fee_records_01,
               jl_data01.ods_lwzxsfsj_fee_records_01_ext,
               jl_data01.zdata_trail_fitting;
DROP INDEX IF EXISTS jl_data01.uq_opt2_flow_gantry_datauuid;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_time_btree;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_gantry_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_section_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_gantry_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_time;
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

# 2. 批量造数（UUIDv7 + 月分区）
(cd "$ROOT/car-monit-flink" && JAVA_HOME=/opt/jdks/jdk21 /opt/jdks/jdk21/bin/java -Xmx2g \
  -jar "$SIM_JAR" \
  --mode=bulk --opt2=true --tables=gantry,fee --seed-trails=true \
  --table-rows=gantry=50000000,fee=50000000,trail=50000000 --rows=50000000 \
  --days=90 --end=2025-11-30T15:59:59Z \
  --threads=8 --vehicle-pool=200000 --copy-format=binary --commit-rows=200000 --skip-analyze=true \
  --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user=postgres --jdbc-password=pg-test-2026 \
  --schema=jl_data01) 2>&1 | tee "$OUT/logs/generate-50m-simulator.log"

# 3. 重建索引（65 已含 trail PK 幂等重建）
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -f "$ROOT/deploy/repro/65_opt2_25m_postload.sql" \
  2>&1 | tee "$OUT/logs/postload-indexes.log"

# 4. 全量 VACUUM (ANALYZE)：修复 fee/fee_ext visibility map（上次实测 P0 建议）
#    VACUUM 不能在事务块内执行，因此用 PGOPTIONS 注入 maintenance_work_mem，每表单条 -c
for tbl in ods_rt_szdn_snapshot_flow_addcode ods_lwzxsfsj_fee_records_01 \
           ods_lwzxsfsj_fee_records_01_ext zdata_trail_fitting; do
  echo "=== VACUUM (ANALYZE) $tbl ==="
  PGOPTIONS='-c maintenance_work_mem=1GB' psql -h 127.0.0.1 -p 5433 -U postgres -d traffic \
    -v ON_ERROR_STOP=1 -c "VACUUM (ANALYZE) jl_data01.$tbl;"
done 2>&1 | tee "$OUT/logs/vacuum-analyze.log"

# 5. 恢复 autovacuum（造数/索引/VACUUM 完成后）
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 \
  -c "ALTER SYSTEM SET autovacuum = on;" -c "SELECT pg_reload_conf();" >/dev/null

echo "[80_rebuild_optimized_50m] DONE"

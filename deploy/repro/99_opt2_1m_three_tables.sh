#!/usr/bin/env bash
# ============================================================================
# opt2 三表 100 万造数 + 索引优化复现（snapshot / feerecords / trail_fitting）
#
# 目标：
#   1) 记录实机环境（仓库版本 / 容器 / PG GUC）；
#   2) 可选：按 01_rebuild_db.sh 重建 opt2 正式表（当前库若停在切名前必须做）；
#   3) 打开 logical（后续 CDC 需要），重启 PG；
#   4) A/B：snapshot 100 万「带二级索引装载」vs「删二级索引装载 + 事后脚本重建」；
#   5) 三表各 100 万：gantry、fee、trail（opt2 模式，fee 自动带 ext 表 1:1）；
#   6) 输出行数 / 表大小 / 索引大小 / 典型查询 EXPLAIN 作为证据。
#
# 用法：
#   REBUILD_DB=1 bash deploy/repro/99_opt2_1m_three_tables.sh   # 重建后造数
#   bash deploy/repro/99_opt2_1m_three_tables.sh                # 库已就绪，直接造数
# 证据：docs/flink/evidence/20261228-opt2-1m-3tables
# ============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLINK_ROOT="$REPO_ROOT/car-monit-flink"
EV="${OUT_DIR:-$REPO_ROOT/docs/flink/evidence/20261228-opt2-1m-3tables}"
PG_HOST="${PG_HOST:-127.0.0.1}"
PG_PORT="${PG_PORT:-5433}"
PG_USER="${PG_USER:-postgres}"
PG_PASS="${PG_PASS:-pg-test-2026}"
PG_DB="${PG_DB:-traffic}"
SCHEMA="${SCHEMA:-jl_data01}"
ROWS="${ROWS:-1000000}"
DAYS="${DAYS:-90}"
DATA_END="${DATA_END:-}"          # 空=模拟器默认（now-12h），便于变更模拟命中热区
THREADS="${THREADS:-4}"
REBUILD_DB="${REBUILD_DB:-0}"
BACKEND_ROOT="${BACKEND_ROOT:-/mnt/d/work/IdeaProjects/car-monit-backend-new}"
JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21}"
SIM_JAR="${SIM_JAR:-$FLINK_ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar}"
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH" PGPASSWORD="$PG_PASS"

mkdir -p "$EV/logs" "$EV/scripts"
cp "$REPO_ROOT"/deploy/repro/99_opt2_1m_three_tables.sh "$EV/scripts/" 2>/dev/null || true

PSQL=(psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DB" -v ON_ERROR_STOP=1)
END_ARGS=()
if [ -n "$DATA_END" ]; then END_ARGS=(--end="$DATA_END"); fi

echo "== 1. 环境快照 =="
{
  echo "# 采集时间: $(date -Is)"
  echo "## 仓库版本"
  for repo in car-monit-api car-monit-backend-new car-monit-front-new; do
    p="$REPO_ROOT/../$repo"
    if [ -d "$p/.git" ]; then
      echo "- $repo: $(git -C "$p" rev-parse --abbrev-ref HEAD) $(git -C "$p" rev-parse --short HEAD) $(git -C "$p" log -1 --format=%s)"
    fi
  done
  echo "## 容器"
  docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}'
  echo "## 资源"
  nproc
  free -g | head -2
  df -h / | tail -1
} > "$EV/00-env.txt" 2>&1

if [ "$REBUILD_DB" = "1" ]; then
  echo "== 1.5 重建库（opt2 切名后正式表） =="
  BACKEND_ROOT="$BACKEND_ROOT" bash "$REPO_ROOT/deploy/repro/01_rebuild_db.sh" \
    > "$EV/logs/00-rebuild-db.log" 2>&1
  tail -3 "$EV/logs/00-rebuild-db.log"
fi

echo "== 2. PG 装载期 GUC + logical（需要重启 cmt-pg18） =="
"${PSQL[@]}" -c "ALTER SYSTEM SET wal_level='logical';" \
  -c "ALTER SYSTEM SET max_replication_slots=10;" \
  -c "ALTER SYSTEM SET max_wal_senders=10;" \
  -c "ALTER SYSTEM SET max_slot_wal_keep_size='16GB';" \
  -c "ALTER SYSTEM SET autovacuum='off';" \
  -c "ALTER SYSTEM SET max_wal_size='16GB';" \
  -c "ALTER SYSTEM SET synchronous_commit='off';" | tee "$EV/logs/01-pg-alter-system.log"
docker restart cmt-pg18 > "$EV/logs/01-pg-restart.log" 2>&1
for i in $(seq 1 60); do
  "${PSQL[@]}" -c 'select 1' > /dev/null 2>&1 && break
  sleep 2
done
"${PSQL[@]}" -c "select name, setting, unit from pg_settings where name in
  ('wal_level','max_replication_slots','max_wal_senders','synchronous_commit','full_page_writes','autovacuum','max_wal_size','max_slot_wal_keep_size','shared_buffers','work_mem','maintenance_work_mem');" \
  | tee "$EV/logs/01-pg-settings.log"

echo "== 2.5 轨迹分区函数/月分区就绪（先清 default 分区，再幂等 02-trail-tables.sql） =="
"${PSQL[@]}" -c "TRUNCATE TABLE $SCHEMA.zdata_trail_fitting;" > "$EV/logs/01-trail-truncate.log" 2>&1
"${PSQL[@]}" -f "$FLINK_ROOT/deploy/sql/opt2/02-trail-tables.sql" \
  > "$EV/logs/01-trail-ddl.log" 2>&1
"${PSQL[@]}" -c "select jl_data01.ensure_trail_partition_month((now() - interval '90 days')::date);
select child.relname from pg_inherits i join pg_class p on p.oid=i.inhparent
join pg_namespace n on n.oid=p.relnamespace join pg_class child on child.oid=i.inhrelid
where n.nspname='$SCHEMA' and p.relname='zdata_trail_fitting' order by 1;" \
  | tee "$EV/logs/01-trail-partitions-before-load.log"

echo "== 3. 索引基线（03-indexes.sql 幂等应用） =="
"${PSQL[@]}" -f "$FLINK_ROOT/deploy/sql/opt2/03-indexes.sql" \
  > "$EV/logs/02-index-baseline.log" 2>&1
"${PSQL[@]}" -c "select tablename, count(*) as idx_count from pg_indexes
 where schemaname='$SCHEMA' and tablename in
 ('ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01','zdata_trail_fitting')
 group by 1 order by 1;" | tee "$EV/logs/02-index-count.log"

echo "== 4. A/B 基线：snapshot 100 万，保留二级索引装载 =="
"${PSQL[@]}" -c "TRUNCATE TABLE $SCHEMA.ods_rt_szdn_snapshot_flow_addcode;" | tee "$EV/logs/03-truncate-baseline.log"
BASE_START=$(date +%s)
java -Xmx3g -jar "$SIM_JAR" --mode=bulk --opt2=true --tables=gantry \
  --rows="$ROWS" --days="$DAYS" "${END_ARGS[@]}" --threads="$THREADS" \
  --commit-rows=0 --copy-format=binary --skip-analyze=false \
  --jdbc-url="jdbc:postgresql://$PG_HOST:$PG_PORT/$PG_DB" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema="$SCHEMA" \
  > "$EV/logs/03-baseline-load-with-indexes.log" 2>&1
BASE_SEC=$(( $(date +%s) - BASE_START ))
echo "baseline_seconds=$BASE_SEC" | tee "$EV/logs/03-baseline-timing.log"
grep -E "数据写入完成|行/s" "$EV/logs/03-baseline-load-with-indexes.log" | tail -2 | tee -a "$EV/logs/03-baseline-timing.log"

echo "== 5. 三表各 100 万（优化：删二级索引 → COPY → 脚本重建） =="
"${PSQL[@]}" -c "TRUNCATE TABLE $SCHEMA.ods_rt_szdn_snapshot_flow_addcode;" \
  -c "TRUNCATE TABLE $SCHEMA.ods_lwzxsfsj_fee_records_01, $SCHEMA.ods_lwzxsfsj_fee_records_01_ext;" \
  -c "TRUNCATE TABLE $SCHEMA.zdata_trail_fitting;" | tee "$EV/logs/04-truncate-all.log"
"${PSQL[@]}" <<'SQL' | tee "$EV/logs/04-drop-secondary-indexes.log"
SET search_path TO jl_data01;
DROP INDEX IF EXISTS ix_opt2_flow_gantry_time;
DROP INDEX IF EXISTS ix_opt2_flow_gantry_time_btree;
DROP INDEX IF EXISTS ix_opt2_flow_gantry_plate_time;
DROP INDEX IF EXISTS ix_opt2_flow_gantry_gantry_time;
DROP INDEX IF EXISTS ix_opt2_flow_gantry_section_time;
DROP INDEX IF EXISTS ix_opt2_flow_fee_time;
DROP INDEX IF EXISTS ix_opt2_flow_fee_plate_time;
DROP INDEX IF EXISTS ix_opt2_flow_fee_gantry_time;
DROP INDEX IF EXISTS ix_opt2_trail_fitting_time;
DROP INDEX IF EXISTS ix_opt2_trail_fitting_plate_time;
DROP INDEX IF EXISTS ix_opt2_trail_fitting_cid;
SQL
OPT_START=$(date +%s)
java -Xmx4g -jar "$SIM_JAR" --mode=bulk --opt2=true --tables=gantry,fee \
  --seed-trails=true --rows="$ROWS" \
  --table-rows="gantry=$ROWS,fee=$ROWS,trail=$ROWS" \
  --days="$DAYS" "${END_ARGS[@]}" --threads="$THREADS" \
  --commit-rows=0 --copy-format=binary --skip-analyze=false \
  --jdbc-url="jdbc:postgresql://$PG_HOST:$PG_PORT/$PG_DB" \
  --jdbc-user="$PG_USER" --jdbc-password="$PG_PASS" --schema="$SCHEMA" \
  > "$EV/logs/04-optimized-load-1m.log" 2>&1
LOAD_SEC=$(( $(date +%s) - OPT_START ))
echo "load_seconds=$LOAD_SEC" | tee "$EV/logs/04-optimized-timing.log"
grep -E "数据写入完成|行/s" "$EV/logs/04-optimized-load-1m.log" | tail -2 | tee -a "$EV/logs/04-optimized-timing.log"

echo "== 6. 事后重建索引（计时） =="
IDX_START=$(date +%s)
{ echo '\timing on'; cat "$FLINK_ROOT/deploy/sql/opt2/03-indexes.sql"; } \
  | psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DB" -v ON_ERROR_STOP=1 \
  > "$EV/logs/05-index-rebuild.log" 2>&1
IDX_SEC=$(( $(date +%s) - IDX_START ))
echo "index_rebuild_seconds=$IDX_SEC" | tee "$EV/logs/05-index-timing.log"
"${PSQL[@]}" -c "ANALYZE $SCHEMA.ods_rt_szdn_snapshot_flow_addcode; ANALYZE $SCHEMA.ods_lwzxsfsj_fee_records_01; ANALYZE $SCHEMA.zdata_trail_fitting;" \
  | tee "$EV/logs/05-analyze.log"

echo "== 7. 结果核验：行数 / 大小 / 分区 =="
"${PSQL[@]}" -c "
SET search_path TO $SCHEMA;
select 'snapshot' as tbl, count(*) from ods_rt_szdn_snapshot_flow_addcode
union all select 'feerecords', count(*) from $SCHEMA.ods_lwzxsfsj_fee_records_01
union all select 'fee_ext', count(*) from $SCHEMA.ods_lwzxsfsj_fee_records_01_ext
union all select 'trail_fitting', count(*) from $SCHEMA.zdata_trail_fitting;
select relname, pg_size_pretty(pg_total_relation_size(c.oid)) as total,
       pg_size_pretty(pg_relation_size(c.oid)) as heap,
       pg_size_pretty(pg_indexes_size(c.oid)) as idx
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='$SCHEMA' and c.relname in
 ('ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01','ods_lwzxsfsj_fee_records_01_ext','zdata_trail_fitting')
order by pg_total_relation_size(c.oid) desc;
select tablename, indexname, pg_size_pretty(pg_relation_size(indexname::regclass)) as idx_size
from pg_indexes where schemaname='$SCHEMA'
 and tablename in ('ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01','zdata_trail_fitting')
order by tablename, indexname;
" | tee "$EV/logs/06-counts-sizes.log"
"${PSQL[@]}" -c "select child.relname, pg_size_pretty(pg_total_relation_size(child.oid)) sz
from pg_inherits i join pg_class parent on parent.oid=i.inhparent
join pg_namespace n on n.oid=parent.relnamespace
join pg_class child on child.oid=i.inhrelid
where n.nspname='$SCHEMA' and parent.relname='zdata_trail_fitting'
order by child.relname;" | tee "$EV/logs/06-trail-partitions.log"

echo "== 8. 典型查询 EXPLAIN（索引是否命中） =="
PLATE=$("${PSQL[@]}" -Atc "select plate from $SCHEMA.ods_rt_szdn_snapshot_flow_addcode
  where snapshottime > now() - interval '7 days' group by plate order by count(*) desc limit 1")
echo "sample_plate=$PLATE" | tee "$EV/logs/07-explain.log"
"${PSQL[@]}" -c "SET search_path TO $SCHEMA;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM ods_rt_szdn_snapshot_flow_addcode
 WHERE plate='$PLATE' AND snapshottime >= now() - interval '7 days' ORDER BY snapshottime DESC LIMIT 20;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM ods_lwzxsfsj_fee_records_01
 WHERE plate='$PLATE' AND transtime >= now() - interval '7 days' ORDER BY transtime DESC LIMIT 20;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM zdata_trail_fitting
 WHERE plate='$PLATE' AND extime >= now() - interval '7 days' ORDER BY extime DESC LIMIT 20;
" | tee -a "$EV/logs/07-explain.log"

echo "[99_opt2_1m_three_tables] done, evidence=$EV"

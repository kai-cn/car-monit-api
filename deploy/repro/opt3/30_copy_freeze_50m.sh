#!/usr/bin/env bash
# 30_copy_freeze_50m.sh — 50M COPY FREEZE 零 WAL 装载与 A/B 索引构建（codev3 适配版）
#
# STAGE 取值：
#   precheck   停大内存进程、备份目标 leaf legacy 行、清非目标 ODS/leaf、切 minimal+max_wal_senders=0 重启 PG
#   smoke      fee/fee_ext 各 5 万 + trail 2 万 leaf FREEZE 冒烟并实测 WAL/行数/路由
#   load       正式装载 fee/fee_ext 各 50M、snapshot 50M、trail 50M（3 目标 leaf），实测 WAL 与 all-visible
#   index_a    A 组（当前 opt3 索引）+ 3 目标 leaf 并行索引 + ANALYZE
#   index_b    B 组（doc 57 覆盖索引 + btree time + section + pg_trgm GIN + 字典索引）+ ANALYZE
set -euo pipefail

ROOT="/workspace/car-monit-api"
SIM_JAR="$ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
JAVA21=/usr/lib/jvm/java-21-openjdk-amd64/bin/java
export PGPASSWORD=pg-test-2026
PSQL=(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 -At -X)

STAGE="${STAGE:-all}"
OUT_DIR="${OUT_DIR:-$ROOT/docs/flink/evidence/20261231-opt3-10m-50m/copy-freeze-50m}"
TARGET_ROWS="${TARGET_ROWS:-50000000}"
DAYS="${DAYS:-88}"
END_UTC="${END_UTC:-2025-11-28T15:59:59Z}"
MONTHS="${MONTHS:-202509,202510,202511}"
SEED="${SEED:-20261272}"
mkdir -p "$OUT_DIR/logs" "$OUT_DIR/indexes-a" "$OUT_DIR/indexes-b"

log() { echo "[$(date '+%F %T')] $*" | tee -a "$OUT_DIR/logs/stage.log"; }
oom_kill() { awk '$1=="oom_kill"{print $2}' /sys/fs/cgroup/memory.events; }
avail_gb() { df -BG --output=avail /workspace | tail -1 | tr -dc '0-9'; }
wal_bytes() { "${PSQL[@]}" -c "SELECT wal_bytes FROM pg_stat_wal"; }

record_metric() {
  local tag="$1" t0="$2" wal0="$3" t1 w1 oom
  t1=$(python3 -c 'import time; print(time.time())')
  w1=$(wal_bytes)
  oom=$(oom_kill)
  python3 - "$OUT_DIR/wal-metrics.jsonl" "$tag" "$t0" "$t1" "$wal0" "$w1" "$oom" << 'PY'
import json, sys, time
path, tag, t0, t1, w0, w1, oom = sys.argv[1:]
rec = {
    'tag': tag, 'finished_at': time.strftime('%F %T'),
    'elapsed_s': round(float(t1) - float(t0), 3),
    'wal_delta_bytes': int(w1) - int(w0),
    'wal_delta_mb': round((int(w1) - int(w0)) / 1048576.0, 3),
    'oom_kill': int(oom),
}
with open(path, 'a', encoding='utf-8') as f:
    f.write(json.dumps(rec, ensure_ascii=False) + '\n')
print(json.dumps(rec, ensure_ascii=False))
PY
}

run_sim() {
  (cd "$ROOT/car-monit-flink" && "$JAVA21" -Xms512m -Xmx1536m -XX:ActiveProcessorCount=4 \
    -jar "$SIM_JAR" \
    --mode=bulk --opt2=true \
    --days="$DAYS" --end="$END_UTC" \
    --vehicle-pool=200000 --copy-format=binary --commit-rows=0 --skip-analyze=true \
    --resume=false --bulk-index-mode=false \
    --jdbc-url="jdbc:postgresql://127.0.0.1:5433/traffic" \
    --jdbc-user=postgres --jdbc-password="$PGPASSWORD" --schema=jl_data01 "$@")
}

recreate_pg() {
  local mode="$1"
  log "重建 cmt-pg18 容器（mode=$mode）"
  docker rm -f cmt-pg18 >/dev/null 2>&1 || true
  if [ "$mode" = "minimal" ]; then
    docker run -d --name cmt-pg18 \
      -e POSTGRES_PASSWORD=pg-test-2026 -e POSTGRES_DB=traffic -e TZ=Asia/Shanghai \
      -v /workspace/pgdata:/var/lib/postgresql -p 5433:5432 --shm-size=256m \
      postgres:18 postgres \
      -c shared_preload_libraries=pg_stat_statements \
      -c shared_buffers=1536MB -c work_mem=32MB -c maintenance_work_mem=1GB -c effective_cache_size=4GB \
      -c max_wal_size=64GB -c min_wal_size=512MB -c checkpoint_timeout=24h -c checkpoint_completion_target=0.9 \
      -c wal_buffers=256MB -c wal_compression=on \
      -c wal_level=minimal -c max_wal_senders=0 -c max_replication_slots=0 \
      -c max_parallel_maintenance_workers=2 -c max_parallel_workers_per_gather=0 \
      -c max_worker_processes=8 -c max_parallel_workers=8 \
      -c random_page_cost=1.1 -c effective_io_concurrency=200 -c synchronous_commit=off \
      -c max_connections=100 -c max_locks_per_transaction=128 \
      -c autovacuum=off -c full_page_writes=off >/dev/null
  else
    docker run -d --name cmt-pg18 \
      -e POSTGRES_PASSWORD=pg-test-2026 -e POSTGRES_DB=traffic -e TZ=Asia/Shanghai \
      -v /workspace/pgdata:/var/lib/postgresql -p 5433:5432 --shm-size=256m \
      postgres:18 postgres \
      -c shared_preload_libraries=pg_stat_statements \
      -c shared_buffers=1536MB -c work_mem=32MB -c maintenance_work_mem=512MB -c effective_cache_size=4GB \
      -c max_wal_size=4GB -c min_wal_size=512MB -c checkpoint_timeout=30min -c checkpoint_completion_target=0.9 \
      -c wal_buffers=256MB -c wal_compression=pglz \
      -c wal_level=logical -c max_wal_senders=10 -c max_replication_slots=10 \
      -c max_parallel_maintenance_workers=2 -c max_parallel_workers_per_gather=0 \
      -c max_worker_processes=8 -c max_parallel_workers=8 \
      -c random_page_cost=1.1 -c effective_io_concurrency=200 -c synchronous_commit=off \
      -c max_connections=100 -c max_locks_per_transaction=128 \
      -c autovacuum=on -c autovacuum_max_workers=2 -c autovacuum_naptime=30s \
      -c autovacuum_vacuum_scale_factor=0.05 -c autovacuum_analyze_scale_factor=0.05 \
      -c full_page_writes=on >/dev/null
  fi
  for _ in $(seq 1 120); do
    if docker exec cmt-pg18 pg_isready -U postgres -d traffic >/dev/null 2>&1; then
      if "${PSQL[@]}" -c "select 1" >/dev/null 2>&1; then break; fi
    fi
    sleep 2
  done
  "${PSQL[@]}" -c "CHECKPOINT;" >/dev/null
  log "PG 参数: wal_level=$("${PSQL[@]}" -c 'show wal_level') max_wal_senders=$("${PSQL[@]}" -c 'show max_wal_senders') full_page_writes=$("${PSQL[@]}" -c 'show full_page_writes') maintenance_work_mem=$("${PSQL[@]}" -c 'show maintenance_work_mem')"
}

stop_nonessential() {
  log "停止 Flink/CDC/Outbox/SearchSync/ES/API/Backend/前端进程"
  pkill -f 'flink-trail-tools-1.0.0.jar job' 2>/dev/null || true
  pkill -f 'flink-trail-cdc-1.0.0.jar' 2>/dev/null || true
  pkill -f 'SearchSyncJob' 2>/dev/null || true
  pkill -f 'pro-business-api-1.0.jar' 2>/dev/null || true
  pkill -f 'ruoyi-admin.jar' 2>/dev/null || true
  pkill -f 'vue-cli-service serve' 2>/dev/null || true
  docker stop cmt-es >/dev/null 2>&1 || true
  sleep 5
}

drop_a_secondary_indexes() {
  "${PSQL[@]}" << 'SQL'
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_plate_time;
DROP INDEX IF EXISTS jl_data01.uq_opt2_flow_fee_cid;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_time_btree;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_plate_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_gantry_time;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_gantry_section_time;
DROP INDEX IF EXISTS jl_data01.uq_opt2_flow_gantry_datauuid;
DROP INDEX IF EXISTS jl_data01.ix_opt2_flow_fee_gantry_time;
SQL
}

precheck_stage() {
  local oom0 avail
  oom0=$(oom_kill); avail=$(avail_gb)
  log "precheck 开始：磁盘可用 ${avail}GB，oom_kill=$oom0"
  [ "$oom0" = "0" ] || { log "ERROR: oom_kill=$oom0 != 0"; exit 1; }
  [ "$avail" -ge 100 ] || { log "ERROR: 磁盘可用不足 100GB"; exit 1; }
  [ -f "$SIM_JAR" ] || { log "ERROR: 缺少 $SIM_JAR"; exit 1; }

  # 备份目标 3 个 leaf 的 legacy 行
  for m in 202509 202510 202511; do
    local cnt
    cnt=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting_v3_p$m")
    log "备份 leaf p$m 的 $cnt 行到 legacy_backup_p$m.bin"
    psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -X -c \
      "COPY jl_data01.zdata_trail_fitting_v3_p$m TO STDOUT WITH (FORMAT binary)" \
      > "$OUT_DIR/legacy_backup_p$m.bin"
  done
  "${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting" > "$OUT_DIR/pre_cleanup_trail_count.txt"

  stop_nonessential

  log "清空非目标 trail leaf 与非目标 ODS/状态表"
  local tables
  tables=$("${PSQL[@]}" -c "
    SELECT c.relname FROM pg_inherits i JOIN pg_class c ON c.oid=i.inhrelid
     WHERE i.inhparent='jl_data01.zdata_trail_fitting'::regclass AND c.relkind='r'
       AND right(c.relname,6) NOT IN ('202509','202510','202511')
    UNION ALL
    SELECT tablename FROM pg_tables WHERE schemaname='jl_data01' AND (
      (tablename LIKE 'ods_rt_szdn_snapshot_flow_%' AND tablename <> 'ods_rt_szdn_snapshot_flow_addcode')
      OR (tablename LIKE 'ods_lwzxsfsj_fee_%' AND tablename NOT IN ('ods_lwzxsfsj_fee_records_01','ods_lwzxsfsj_fee_records_01_ext'))
      OR tablename LIKE 'ods_szdn_province_border_vehicle_weight%'
      OR tablename LIKE 'ods_cxzt_%'
      OR tablename IN ('zdata_trail_cid_anchor','zdata_trail_unfitting','search_sync_outbox')
    )")
  for t in $tables; do
    "${PSQL[@]}" -c "TRUNCATE TABLE jl_data01.\"$t\"" >/dev/null
  done
  # 目标 snapshot 表也在 precheck 截断（smoke 断言 snapshot=0；正式 load 的 FREEZE 事务会再次 TRUNCATE 精确装载 50M）
  "${PSQL[@]}" -c "TRUNCATE TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode" >/dev/null
  if "${PSQL[@]}" -c "SELECT to_regclass('jl_data01.zdata_trail_fitting_patch') IS NOT NULL" | grep -q t; then
    "${PSQL[@]}" -c "TRUNCATE TABLE jl_data01.zdata_trail_fitting_patch" >/dev/null
  fi
  drop_a_secondary_indexes
  "${PSQL[@]}" -c "DROP INDEX IF EXISTS jl_data01.ix_trail_v3_cid; DROP INDEX IF EXISTS jl_data01.ix_trail_v3_extime; DROP INDEX IF EXISTS jl_data01.ix_trail_v3_plate_extime; DROP INDEX IF EXISTS jl_data01.ix_trail_v3_plate_trgm;" >/dev/null

  # Kafka 历史积压截断到末端（先取 topic 分区写 JSON 给 delete-records）
  python3 - "$OUT_DIR" << 'PY'
import json, os, subprocess, sys
out = sys.argv[1]
r = subprocess.run(['docker', 'exec', 'cmt-kafka', '/opt/kafka/bin/kafka-get-offsets.sh',
                    '--bootstrap-server', 'localhost:9092', '--topic', 'device-raw-data'],
                   capture_output=True, text=True)
parts = []
for line in r.stdout.splitlines():
    line = line.strip()
    if line.startswith('device-raw-data:'):
        _, p, off = line.split(':')
        parts.append({'topic': 'device-raw-data', 'partition': int(p), 'offset': int(off)})
if parts:
    path = os.path.join(out, 'kafka-delete-offsets.json')
    json.dump({'partitions': parts, 'version': 1}, open(path, 'w'))
    subprocess.run(['docker', 'cp', path, 'cmt-kafka:/tmp/kafka-delete-offsets.json'], check=True)
    r2 = subprocess.run(['docker', 'exec', 'cmt-kafka', '/opt/kafka/bin/kafka-delete-records.sh',
                         '--bootstrap-server', 'localhost:9092',
                         '--offset-json-file', '/tmp/kafka-delete-offsets.json'],
                        capture_output=True, text=True)
    open(os.path.join(out, 'logs', 'kafka-delete-records.log'), 'w').write(r2.stdout + r2.stderr)
    print('kafka delete-records rc=', r2.returncode)
PY

  # 删除非活跃逻辑槽并重置 auto.conf，避免 minimal + max_replication_slots=0 启动失败
  "${PSQL[@]}" -c "SELECT pg_drop_replication_slot(slot_name) FROM pg_replication_slots WHERE NOT active" >/dev/null || true
  "${PSQL[@]}" -c "ALTER SYSTEM RESET ALL;" >/dev/null
  "${PSQL[@]}" -c "CHECKPOINT;" >/dev/null
  recreate_pg minimal
  log "precheck 完成：磁盘可用 $(avail_gb)GB，wal_level=$("${PSQL[@]}" -c 'show wal_level')"
}

smoke_stage() {
  local wl; wl=$("${PSQL[@]}" -c 'show wal_level')
  [ "$wl" = "minimal" ] || { log "ERROR: smoke 前 wal_level=$wl，非 minimal"; exit 1; }

  local t0 w0
  t0=$(python3 -c 'import time; print(time.time())'); w0=$(wal_bytes)
  run_sim --tables=fee --seed-trails=false --table-rows=fee=50000 --rows=50000 \
    --threads=1 --freeze=true --seed=20261272 > "$OUT_DIR/logs/smoke-fee.log" 2>&1
  record_metric "smoke_fee_50k" "$t0" "$w0" | tee -a "$OUT_DIR/logs/stage.log"
  grep -E "批量生成完成|写入耗时|吞吐|异常|Exception" "$OUT_DIR/logs/smoke-fee.log" | tail -5 || true

  t0=$(python3 -c 'import time; print(time.time())'); w0=$(wal_bytes)
  run_sim --tables=trail --seed-trails=true --table-rows=trail=20000 --rows=20000 \
    --threads=4 --freeze=true --freeze-pipeline=true --trail-partition-freeze=true \
    --trail-partition-months="$MONTHS" --seed=20261273 > "$OUT_DIR/logs/smoke-trail.log" 2>&1
  record_metric "smoke_trail_20k" "$t0" "$w0" | tee -a "$OUT_DIR/logs/stage.log"
  grep -E "分区路由|分区直写|批量生成完成|异常|Exception|ERROR" "$OUT_DIR/logs/smoke-trail.log" | tail -10 || true

  local cf ce cs ctr
  cf=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01")
  ce=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext")
  cs=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode")
  ctr=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting")
  log "smoke 行数: fee=$cf fee_ext=$ce snapshot=$cs trail_total=$ctr（期望 fee=50000 fee_ext=50000 snapshot=0 trail_total=20000）"
  python3 - "$OUT_DIR/smoke_summary.json" "$cf" "$ce" "$cs" "$ctr" << 'PY'
import json, sys
p, cf, ce, cs, ctr = sys.argv[1], *map(int, sys.argv[2:])
ok = (cf == 50000 and ce == 50000 and ctr == 20000 and cs == 0)
json.dump({'fee': cf, 'fee_ext': ce, 'snapshot': cs, 'trail_total': ctr, 'pass': ok}, open(p, 'w'), indent=2)
if not ok:
    raise SystemExit('smoke 行数核验失败: ' + open(p).read())
PY
}

load_stage() {
  local wl; wl=$("${PSQL[@]}" -c 'show wal_level')
  [ "$wl" = "minimal" ] || { log "ERROR: load 前 wal_level=$wl，非 minimal"; exit 1; }
  [ "$(oom_kill)" = "0" ] || { log "ERROR: oom_kill 非 0"; exit 1; }
  local p_cf p_cs p_ctr
  p_cf=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01")
  p_cs=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode")
  p_ctr=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting")
  if [ "$p_cf" != "$TARGET_ROWS" ] || [ "$p_cs" != "$TARGET_ROWS" ] || [ "$p_ctr" != "$TARGET_ROWS" ]; then
    drop_a_secondary_indexes
  else
    log "四表均为目标行数（${p_cf}/${p_cs}/${p_ctr}），保留已有索引跳过 drop_a_secondary_indexes"
  fi

  touch "$OUT_DIR/load_started.flag"
  local t0 w0
  local cf ce cs ctr tleaf
  local sum_sql="" m
  IFS=',' read -ra m_arr <<< "$MONTHS"
  for m in "${m_arr[@]}"; do
    m=$(echo "$m" | tr -d ' ')
    if [ -z "$sum_sql" ]; then sum_sql="SELECT count(*) c FROM jl_data01.zdata_trail_fitting_v3_p$m"
    else sum_sql="$sum_sql UNION ALL SELECT count(*) FROM jl_data01.zdata_trail_fitting_v3_p$m"; fi
  done

  # 1. fee + fee_ext 各 50M（若已完成精确 50M 则跳过，支持沙箱重启断点续跑）
  cf=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01")
  ce=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext")
  if [ "$cf" = "$TARGET_ROWS" ] && [ "$ce" = "$TARGET_ROWS" ]; then
    log "fee/fee_ext 已为 $cf/$ce，跳过重复装载"
  else
    t0=$(python3 -c 'import time; print(time.time())'); w0=$(wal_bytes)
    run_sim --tables=fee --seed-trails=false --table-rows="fee=$TARGET_ROWS,fee_ext=$TARGET_ROWS" \
      --rows="$TARGET_ROWS" --threads=1 --freeze=true --seed="$SEED" \
      > "$OUT_DIR/logs/load-fee.log" 2>&1
    record_metric "load_fee_feeext_${TARGET_ROWS}" "$t0" "$w0" | tee -a "$OUT_DIR/logs/stage.log"
    grep -E "批量生成完成|各表行数|客户端 CPU|Exception|ERROR" "$OUT_DIR/logs/load-fee.log" | tail -6 || true
    "${PSQL[@]}" -c "ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01; ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01_ext;" >/dev/null
    cf=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01")
    ce=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext")
    [ "$cf" = "$TARGET_ROWS" ] && [ "$ce" = "$TARGET_ROWS" ] || { log "ERROR: fee 装载后行数异常 cf=$cf ce=$ce"; exit 1; }
  fi

  # 2. snapshot 50M（断点续跑）
  cs=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode")
  if [ "$cs" = "$TARGET_ROWS" ]; then
    log "snapshot 已为 $cs，跳过重复装载"
  else
    t0=$(python3 -c 'import time; print(time.time())'); w0=$(wal_bytes)
    run_sim --tables=gantry --seed-trails=false --table-rows="gantry=$TARGET_ROWS" \
      --rows="$TARGET_ROWS" --threads=1 --freeze=true --seed=$((SEED + 1)) \
      > "$OUT_DIR/logs/load-snapshot.log" 2>&1
    record_metric "load_snapshot_${TARGET_ROWS}" "$t0" "$w0" | tee -a "$OUT_DIR/logs/stage.log"
    grep -E "批量生成完成|各表行数|客户端 CPU|Exception|ERROR" "$OUT_DIR/logs/load-snapshot.log" | tail -6 || true
    "${PSQL[@]}" -c "ANALYZE jl_data01.ods_rt_szdn_snapshot_flow_addcode;" >/dev/null
    cs=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode")
    [ "$cs" = "$TARGET_ROWS" ] || { log "ERROR: snapshot 装载后行数异常 cs=$cs"; exit 1; }
  fi

  # 3. trail 50M（3 目标 leaf 直写 FREEZE，断点续跑）
  ctr=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting")
  tleaf=$("${PSQL[@]}" -c "SELECT sum(c) FROM ($sum_sql) s")
  if [ "$ctr" = "$TARGET_ROWS" ] && [ "$tleaf" = "$TARGET_ROWS" ]; then
    log "trail 已为 total=$ctr leaves=$tleaf，跳过重复装载"
  else
    t0=$(python3 -c 'import time; print(time.time())'); w0=$(wal_bytes)
    run_sim --tables=trail --seed-trails=true --table-rows="trail=$TARGET_ROWS" \
      --rows="$TARGET_ROWS" --threads=4 --freeze=true --freeze-pipeline=true --trail-partition-freeze=true \
      --trail-partition-months="$MONTHS" --seed=$((SEED + 2)) \
      > "$OUT_DIR/logs/load-trail.log" 2>&1
    record_metric "load_trail_${TARGET_ROWS}" "$t0" "$w0" | tee -a "$OUT_DIR/logs/stage.log"
    grep -E "分区直写|批量生成完成|各表行数|客户端 CPU|Exception|ERROR" "$OUT_DIR/logs/load-trail.log" | tail -8 || true
    "${PSQL[@]}" -c "ANALYZE jl_data01.zdata_trail_fitting;" >/dev/null
    ctr=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting")
    tleaf=$("${PSQL[@]}" -c "SELECT sum(c) FROM ($sum_sql) s")
    [ "$ctr" = "$TARGET_ROWS" ] && [ "$tleaf" = "$TARGET_ROWS" ] || { log "ERROR: trail 装载后行数异常 ctr=$ctr tleaf=$tleaf"; exit 1; }
  fi

  # 精确行数与 all-visible 核验
  cf=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01")
  ce=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext")
  cs=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode")
  ctr=$("${PSQL[@]}" -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting")
  tleaf=$("${PSQL[@]}" -c "SELECT sum(c) FROM ($sum_sql) s")
  log "load 后精确行数: fee=$cf fee_ext=$ce snapshot=$cs trail_total=$ctr trail_target_leaves=$tleaf 磁盘可用=$(avail_gb)GB oom_kill=$(oom_kill)"
  "${PSQL[@]}" -c "SELECT relname, relpages, relallvisible, round(100.0*relallvisible/GREATEST(relpages,1),2) FROM pg_class WHERE relname IN ('ods_lwzxsfsj_fee_records_01','ods_lwzxsfsj_fee_records_01_ext','ods_rt_szdn_snapshot_flow_addcode','zdata_trail_fitting_v3_p202509','zdata_trail_fitting_v3_p202510','zdata_trail_fitting_v3_p202511') ORDER BY relname" | tee "$OUT_DIR/allvisible_after_load.txt"
  python3 - "$OUT_DIR/load_summary.json" "$cf" "$ce" "$cs" "$ctr" "$tleaf" "$TARGET_ROWS" << 'PY'
import json, sys
p = sys.argv[1]
cf, ce, cs, ctr, tleaf, target = map(int, sys.argv[2:])
ok = (cf == target and ce == target and cs == target and ctr == target and tleaf == target)
json.dump({'fee': cf, 'fee_ext': ce, 'snapshot': cs, 'trail_total': ctr,
           'trail_target_leaves': tleaf, 'target': target, 'pass': ok}, open(p, 'w'), indent=2)
print('load pass=', ok)
PY
}

index_a_stage() {
  local t0 w0
  log "构建 A 组索引（opt3 现状）"
  t0=$(python3 -c 'import time; print(time.time())'); w0=$(wal_bytes)
  python3 - << 'PYEOF' > "$OUT_DIR/logs/index-a-nondeffered.log"
import subprocess, sys, os
env = dict(os.environ, PGPASSWORD='pg-test-2026')
idxs = [
  ('ix_opt2_flow_fee_time', "CREATE INDEX ix_opt2_flow_fee_time ON jl_data01.ods_lwzxsfsj_fee_records_01 (transtime)"),
  ('ix_opt2_flow_fee_plate_time', "CREATE INDEX ix_opt2_flow_fee_plate_time ON jl_data01.ods_lwzxsfsj_fee_records_01 (plate, transtime)"),
  ('uq_opt2_flow_fee_cid', "CREATE UNIQUE INDEX uq_opt2_flow_fee_cid ON jl_data01.ods_lwzxsfsj_fee_records_01 USING btree (cid) WHERE (cid IS NOT NULL)"),
  ('ix_opt2_flow_gantry_time', "CREATE INDEX ix_opt2_flow_gantry_time ON jl_data01.ods_rt_szdn_snapshot_flow_addcode USING brin (snapshottime) WITH (pages_per_range = 32)"),
  ('ix_opt2_flow_gantry_plate_time', "CREATE INDEX ix_opt2_flow_gantry_plate_time ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (plate, snapshottime)"),
  ('uq_opt2_flow_gantry_datauuid', "CREATE UNIQUE INDEX uq_opt2_flow_gantry_datauuid ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (datauuid)"),
]
def run(sql, check=True):
    return subprocess.run(['psql','-h','127.0.0.1','-p','5433','-U','postgres','-d','traffic','-v','ON_ERROR_STOP=1','-At','-c',sql], env=env, capture_output=True, text=True, check=check)
for name, ddl in idxs:
    valid = run(f"SELECT coalesce((SELECT indisvalid FROM pg_index WHERE indexrelid='jl_data01.{name}'::regclass), false)", check=False).stdout.strip() == 't'
    if valid:
        print(f'skip valid index {name}', flush=True)
        continue
    run(f"DROP INDEX IF EXISTS jl_data01.{name}")
    r = run(f"SET maintenance_work_mem='1GB'; SET max_parallel_maintenance_workers=2; {ddl};", check=False)
    if r.returncode != 0:
        print(r.stderr, flush=True)
        sys.exit(r.returncode)
    print(f'built {name}', flush=True)
PYEOF
  record_metric "index_a_flow_btree" "$t0" "$w0" | tee -a "$OUT_DIR/logs/stage.log"

  for spec in "ix_trail_v3_cid|cid_idx|(cid)" "ix_trail_v3_extime|extime_idx|(extime)" "ix_trail_v3_plate_extime|plate_extime_idx|(plate, extime)"; do
    local iname suf def
    IFS='|' read -r iname suf def <<< "$spec"
    local ok_part
    ok_part=$("${PSQL[@]}" -c "SELECT count(*) FROM pg_inherits WHERE inhparent='jl_data01.${iname}'::regclass" 2>/dev/null || echo 0)
    local valid_p
    valid_p=$("${PSQL[@]}" -c "SELECT coalesce((SELECT indisvalid FROM pg_index WHERE indexrelid='jl_data01.${iname}'::regclass), false)" 2>/dev/null || echo false)
    if [ "$valid_p" = "t" ] && [ "$ok_part" -ge 3 ]; then
      log "跳过已 valid 分区索引 $iname (children=$ok_part)"
      continue
    fi
    "${PSQL[@]}" -c "DROP INDEX IF EXISTS jl_data01.${iname};" >/dev/null 2>&1 || true
    python3 "$ROOT/deploy/repro/opt3/parallel_indexes_opt3.py" \
      --parent zdata_trail_fitting --index-name "$iname" --child-suffix "$suf" \
      --definition "$def" --months "$MONTHS" --concurrency 3 --mem 512MB --workers 1 --drop-parent-first \
      --out-dir "$OUT_DIR/indexes-a" --tag "a_$iname"
  done

  "${PSQL[@]}" -c "ANALYZE jl_data01.ods_rt_szdn_snapshot_flow_addcode; ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01; ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01_ext; ANALYZE jl_data01.zdata_trail_fitting;" >/dev/null
  "${PSQL[@]}" -c "SELECT indexname, pg_size_pretty(pg_relation_size(quote_ident(schemaname)||'.'||quote_ident(indexname))) FROM pg_indexes WHERE schemaname='jl_data01' AND tablename IN ('ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01') ORDER BY 1" | tee "$OUT_DIR/index_a_sizes.txt"
  log "index_a 完成，oom_kill=$(oom_kill)"
}

index_b_stage() {
  local t0 w0
  log "构建 B 组增量索引（doc 57 覆盖索引 + btree time + section + trgm GIN + 字典索引）"
  t0=$(python3 -c 'import time; print(time.time())')
  w0=$(wal_bytes)
  "${PSQL[@]}" > "$OUT_DIR/logs/index-b-flow.log" 2>&1 << 'SQL'
\timing on
SET maintenance_work_mem = '1GB';
SET max_parallel_maintenance_workers = 2;
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_time_btree
  ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_gantry_time
  ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (gantry_id, snapshottime)
  INCLUDE (section_id, plate_color, car_type);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_section_time
  ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (section_id, snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_gantry_time
  ON jl_data01.ods_lwzxsfsj_fee_records_01 (gantry_id, transtime)
  INCLUDE (plate_color, trade_type, trans_type, vehicle_class, vehicle_type);
CREATE INDEX IF NOT EXISTS ix_zdata_location_dict_standard_code
  ON jl_data01.zdata_location_dict (standard_code);
SQL
  record_metric "index_b_flow_btree_and_dict" "$t0" "$w0" | tee -a "$OUT_DIR/logs/stage.log"

  t0=$(python3 -c 'import time; print(time.time())')
  w0=$(wal_bytes)
  python3 "$ROOT/deploy/repro/opt3/parallel_indexes_opt3.py" \
    --parent zdata_trail_fitting --index-name ix_trail_v3_plate_trgm --child-suffix plate_trgm_idx \
    --definition "USING gin (plate gin_trgm_ops)" --months "$MONTHS" \
    --concurrency 2 --mem 512MB --workers 0 \
    --out-dir "$OUT_DIR/indexes-b" --tag "b_ix_trail_v3_plate_trgm"
  record_metric "index_b_trail_gin" "$t0" "$w0" | tee -a "$OUT_DIR/logs/stage.log"

  "${PSQL[@]}" -c "ANALYZE jl_data01.ods_rt_szdn_snapshot_flow_addcode; ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01; ANALYZE jl_data01.zdata_trail_fitting" >/dev/null 2>&1 || true
  "${PSQL[@]}" -c "ANALYZE jl_data01.zdata_trail_fitting; ANALYZE jl_data01.zdata_location_dict;" >/dev/null
  "${PSQL[@]}" -c "SELECT indexname, pg_size_pretty(pg_relation_size(quote_ident(schemaname)||'.'||quote_ident(indexname))) FROM pg_indexes WHERE schemaname='jl_data01' AND tablename IN ('ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01') ORDER BY 1" | tee "$OUT_DIR/index_b_sizes.txt"
  log "index_b 完成，oom_kill=$(oom_kill)"
}

profile_stage() {
  "${PSQL[@]}" << 'SQL' | tee "$OUT_DIR/db_profile.txt"
SELECT c.relname, pg_size_pretty(pg_relation_size(c.oid)) AS heap,
       pg_size_pretty(pg_indexes_size(c.oid)) AS idx,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS total,
       c.relpages, c.relallvisible,
       round(100.0 * c.relallvisible / GREATEST(c.relpages, 1), 2) AS allvis_pct
FROM pg_class c
WHERE c.relname IN ('ods_lwzxsfsj_fee_records_1', 'ods_lwzxsfsj_fee_records_01', 'ods_lwzxsfsj_fee_records_01_ext',
                    'ods_rt_szdn_snapshot_flow_addcode', 'zdata_trail_fitting_v3_p202509',
                    'zdata_trail_fitting_v3_p202510', 'zdata_trail_fitting_v3_p202511');
SQL
  df -h /workspace | tee -a "$OUT_DIR/db_profile.txt"
}

case "$STAGE" in
  precheck) precheck_stage ;;
  smoke) smoke_stage ;;
  load) load_stage ;;
  index_a) index_a_stage ;;
  index_b) index_b_stage ;;
  profile) profile_stage ;;
  all) precheck_stage; smoke_stage; load_stage; index_a_stage ;;
  *) echo "unknown STAGE=$STAGE" >&2; exit 2 ;;
esac

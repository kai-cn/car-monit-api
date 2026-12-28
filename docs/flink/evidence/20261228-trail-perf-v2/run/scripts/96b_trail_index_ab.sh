#!/usr/bin/env bash
# 2026-12-28 索引构建 A/B：父表串行 CREATE INDEX vs 逐 leaf 分区并发 CREATE INDEX + 父表 ATTACH
# 在 traffic_ab 20M 数据集上执行；结果写入 OUT/logs/index-ab/
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${OUT_DIR:-$ROOT/docs/flink/evidence/20261228-trail-perf-v2/run}"
export PGPASSWORD=pg-test-2026
mkdir -p "$OUT/logs/index-ab" "$OUT/indexes/ab"
CSV="$OUT/logs/index-ab/summary.csv"
echo "case,mode,concurrency,mem,workers,elapsed_s,attach_s,valid_children" > "$CSV"

psql_ab() { psql -h 127.0.0.1 -p 5433 -U postgres -d traffic_ab "$@"; }

drop_idx() {
  local name="$1"
  psql_ab -q -v ON_ERROR_STOP=1 -c "DROP INDEX IF EXISTS jl_data01.${name};" \
    -c "DO \$\$ DECLARE r record; BEGIN FOR r IN SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='jl_data01' AND c.relname LIKE '%_${name}' AND c.relkind='i' LOOP EXECUTE format('DROP INDEX IF EXISTS jl_data01.%I', r.relname); END LOOP; END \$\$;"
}

run_serial() {
  local tag="$1" name="$2" def="$3" mem="$4" workers="$5"
  drop_idx "$name"
  local log="$OUT/logs/index-ab/${tag}.log"
  local t0
  t0=$(date +%s)
  {
    printf "SET maintenance_work_mem='%s';\nSET max_parallel_maintenance_workers=%s;\n" "$mem" "$workers"
    printf '\\timing on\n'
    printf "CREATE INDEX %s ON jl_data01.zdata_trail_fitting %s;\n" "$name" "$def"
  } | psql_ab -v ON_ERROR_STOP=1 > "$log" 2>&1
  local elapsed=$(( $(date +%s) - t0 ))
  local valid
  valid=$(psql_ab -tAc "select count(*) from pg_index i join pg_class c on c.oid=i.indexrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname='jl_data01' and c.relname like '%_${name}' and i.indisvalid;")
  echo "${tag},serial,1,${mem},${workers},${elapsed},0,${valid}" | tee -a "$CSV"
}

run_parallel() {
  local tag="$1" name="$2" def="$3" conc="$4" mem="$5" workers="$6"
  drop_idx "$name"
  local log="$OUT/logs/index-ab/${tag}.log"
  local t0
  t0=$(date +%s)
  python3 "$ROOT/deploy/repro/97_trail_parallel_indexes.py" \
    --db traffic_ab --out-dir "$OUT/indexes/ab" --tag "$tag" \
    --index-name "$name" --definition "$def" \
    --concurrency "$conc" --mem "$mem" --workers "$workers" > "$log" 2>&1
  local elapsed=$(( $(date +%s) - t0 ))
  local attach
  attach=$(python3 -c "import json;d=json.load(open('$OUT/indexes/ab/${tag}.json'));print(d['attach']['elapsed_s'] if d['attach'] else 0)")
  local valid
  valid=$(psql_ab -tAc "select count(*) from pg_index i join pg_class c on c.oid=i.indexrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname='jl_data01' and c.relname like '%_${name}' and i.indisvalid;")
  echo "${tag},parallel,${conc},${mem},${workers},${elapsed},${attach},${valid}" | tee -a "$CSV"
}

# 1. btree (plate, extime)
run_serial   "btree-serial-512m"    "ix_opt2_trail_fitting_plate_time" "(plate, extime)" 512MB 2
run_parallel "btree-par3-512m"      "ix_opt2_trail_fitting_plate_time" "(plate, extime)" 3 512MB 1
run_parallel "btree-par4-512m"      "ix_opt2_trail_fitting_plate_time" "(plate, extime)" 4 512MB 1
# 2. trgm GIN
run_serial   "gin-serial-512m"      "ix_opt2_trail_fitting_plate_trgm" "USING gin (plate gin_trgm_ops)" 512MB 0
run_parallel "gin-par3-512m"        "ix_opt2_trail_fitting_plate_trgm" "USING gin (plate gin_trgm_ops)" 3 512MB 0
run_parallel "gin-par4-512m"        "ix_opt2_trail_fitting_plate_trgm" "USING gin (plate gin_trgm_ops)" 4 512MB 0
echo "INDEX AB DONE" | tee "$OUT/logs/index-ab/DONE"
run_parallel "gin-par3-1g"         "ix_opt2_trail_fitting_plate_trgm" "USING gin (plate gin_trgm_ops)" 3 1GB 0

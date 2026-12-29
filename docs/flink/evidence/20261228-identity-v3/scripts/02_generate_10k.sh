#!/usr/bin/env bash
# 67/68 号标识契约验收造数：1 万条轨迹 + 8 张流水表（opt2 布局 + ext 1:1）
# 用法：PGPASSWORD=... bash 02_generate_10k.sh
# 线程数固定为 4：68 号 §6 P1-4 修复后（worker 确定性配额 + 固定雪花时钟 + 确定性采样），
# 同 seed/并行度下重复运行逐表 md5 一致（见 results/04_reproducibility.txt）；
# 轨迹点覆盖 8 类（P1-5 补齐 FeeRecord/StationCapture/BorderWeighing）。
set -euo pipefail

API_ROOT=${API_ROOT:-/workspace/car-monit-api}
JAVA_HOME=/opt/jdks/jdk21
JAR="$API_ROOT/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
PGUSER=${PGUSER:-postgres}
PGPASSWORD=${PGPASSWORD:?请先 export PGPASSWORD（本地验证环境口令见 deploy/repro 脚本）}
export PGPASSWORD
PG="postgresql://${PGUSER}@127.0.0.1:5433/traffic"
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
LOG="$SCRIPT_DIR/../logs/02_generate_10k.log"

psql "$PG" -v ON_ERROR_STOP=1 -c "TRUNCATE jl_identity.zdata_trail_fitting, jl_identity.zdata_trail_fitting_patch, jl_identity.zdata_trail_cid_anchor, jl_identity.ods_rt_szdn_snapshot_flow_addcode, jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode, jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext, jl_identity.ods_rt_szdn_snapshot_flow_stationcapture_addcode, jl_identity.ods_cxzt_fwqclls, jl_identity.ods_szdn_province_border_vehicle_weight_newstructure, jl_identity.ods_lwzxsfsj_fee_records_01, jl_identity.ods_lwzxsfsj_fee_records_01_ext, jl_identity.ods_lwzxsfsj_fee_station_enter_01, jl_identity.ods_lwzxsfsj_fee_station_enter_01_ext, jl_identity.ods_lwzxsfsj_fee_station_exit_01, jl_identity.ods_lwzxsfsj_fee_station_exit_01_ext" >/dev/null

cd "$API_ROOT/car-monit-flink"
env JAVA_HOME="$JAVA_HOME" "$JAVA_HOME/bin/java" -Xmx2g \
  -jar "$JAR" \
  --mode=bulk --opt2=true \
  --tables=gantry,prov,station,service,weight,fee,enter,exit \
  --rows=10000 \
  --table-rows=gantry=120000,prov=60000,station=20000,service=3000,weight=5000,fee=100000,enter=15000,exit=15000,trail=10000 \
  --seed-trails=true --days=90 --end=2025-11-30T15:59:59Z \
  --threads=4 --vehicle-pool=200 --copy-format=binary --commit-rows=0 --skip-analyze=true \
  --jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic --jdbc-user="$PGUSER" --jdbc-password="$PGPASSWORD" \
  --schema=jl_identity 2>&1 | tee "$LOG"

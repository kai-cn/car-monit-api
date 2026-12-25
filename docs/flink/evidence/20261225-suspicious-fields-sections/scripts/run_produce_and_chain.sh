#!/usr/bin/env bash
# 在 WSL 内执行：可疑模式模拟器 produce -> API 同步抓拍/交易到 Redis -> 分离生成 car_uspicious -> backend 任务 113 落库
set -uo pipefail
EV=/mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-suspicious-fields-sections
export PGPASSWORD=pg-test-2026
PSQL="psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -At"

echo "=== 0. pre counts ==="
$PSQL -c "select 'snap_today_before='||count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode where snapshottime >= '2026-12-25 00:00:00';"
$PSQL -c "select 'fee_today_before='||count(*) from jl_data01.ods_lwzxsfsj_fee_records_01 where transtime >= '2026-12-25 00:00:00';"
$PSQL -c "select 'suspicious_db_before='||count(*) from carmonit.car_suspicious where del_flag='0';"

echo "=== 1. produce with CAR_MONIT_SIM_SUSPICIOUS_RATE=0.5 ==="
START=$(date -u -d '3 hours ago' +%Y-%m-%dT%H:%M:%SZ)
export CAR_MONIT_SIM_SUSPICIOUS_RATE=0.5
START="$START" RATE=4 DURATION=150 TIME_SCALE=60 DRAIN=20 \
  bash /mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-ui-produce-trail/scripts/wsl_run_produce.sh
rc=$?
echo "produce rc=$rc"
if [ "$rc" != "0" ]; then exit $rc; fi

echo "=== 2. post-produce PG counts ==="
$PSQL -c "select 'snap_today_after_produce='||count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode where snapshottime >= '2026-12-25 00:00:00';"
$PSQL -c "select 'fee_today_after_produce='||count(*) from jl_data01.ods_lwzxsfsj_fee_records_01 where transtime >= '2026-12-25 00:00:00';"

echo "=== 3. trigger API syncSuspiciousCar1 (starTime=0 -> query today) ==="
orig=$(docker exec redis-single redis-cli --raw GET sys_config:syncSuspiciousCar_time)
echo "orig redis sys_config:syncSuspiciousCar_time=$orig" | tee "$EV/logs/star_time_orig.txt"
docker exec redis-single redis-cli SET sys_config:syncSuspiciousCar_time '"0"' > /dev/null
curl -s -m 60 "http://127.0.0.1:9902/base/sysutilTest/syncSuspiciousCar1" -w " HTTP=%{http_code}\n"

# 等待异步 10 个分页任务写完 js_car_snapshot* 与 js_car_reerecords*（连续 3 次 key 数稳定）
prev=-1; stable=0
for i in $(seq 1 45); do
  sleep 3
  snap=$(docker exec redis-single redis-cli --scan --pattern 'js_car_snapshot*' | wc -l)
  fee=$(docker exec redis-single redis-cli --scan --pattern 'js_car_reerecords*' | wc -l)
  total=$((snap + fee))
  echo "wait t=$((i*3))s snapshot_keys=$snap fee_keys=$fee"
  if [ "$snap" -gt 50 ] && [ "$total" = "$prev" ]; then
    stable=$((stable+1))
    if [ "$stable" -ge 3 ]; then break; fi
  else
    stable=0
  fi
  prev=$total
done

# 恢复 starTime 原值
docker exec redis-single redis-cli SET sys_config:syncSuspiciousCar_time "$orig" > /dev/null

echo "=== 4. trigger separateSnapshotFlowTimeList ==="
curl -s -m 300 "http://127.0.0.1:9902/base/sysutilTest/separateSnapshotFlowTimeList" -w " HTTP=%{http_code}\n"
sleep 2

echo "=== 5. Redis car_uspicious keys ==="
usp_count=$(docker exec redis-single redis-cli --scan --pattern 'car_uspicious*' | wc -l)
echo "car_uspicious keys = $usp_count"
docker exec redis-single redis-cli --scan --pattern 'car_uspicious*' | head -10
echo "=== done part A (now run backend job 113) ==="

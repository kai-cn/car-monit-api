#!/usr/bin/env bash
# 触发 API 可疑车辆生成（syncSuspiciousCar1 -> separateSnapshotFlowTimeList）并观察 Redis
set -uo pipefail
echo "== before keys =="
for pat in 'js_car_snapshot*' 'js_car_reerecords*' 'js_car_trail_fitting*' 'car_uspicious*'; do
  echo -n "$pat="; docker exec redis-single redis-cli --scan --pattern "$pat" 2>/dev/null | wc -l
done
echo "== set syncSuspiciousCar_time=\"0\" (today) =="
docker exec redis-single redis-cli --raw GET sys_config:syncSuspiciousCar_time > /tmp/old_star_time.txt
docker exec redis-single redis-cli SET sys_config:syncSuspiciousCar_time '"0"' >/dev/null
echo "== trigger syncSuspiciousCar1 =="
curl -s -m 60 "http://127.0.0.1:9902/base/sysutilTest/syncSuspiciousCar1" -w " HTTP=%{http_code}\n"
for i in $(seq 1 15); do
  sleep 2
  snap=$(docker exec redis-single redis-cli --scan --pattern 'js_car_snapshot*' 2>/dev/null | wc -l)
  fee=$(docker exec redis-single redis-cli --scan --pattern 'js_car_reerecords*' 2>/dev/null | wc -l)
  fit=$(docker exec redis-single redis-cli --scan --pattern 'js_car_trail_fitting*' 2>/dev/null | wc -l)
  echo "t=$((i*2))s snapshot=$snap fee=$fee fitting=$fit"
  if [ "$snap" -gt 0 ]; then break; fi
done
echo -n "test plate snapshot key exists: "; docker exec redis-single redis-cli EXISTS 'js_car_snapshot20261225:200R50041360804011@@赣A9T25T'
echo "== trigger separateSnapshotFlowTimeList =="
curl -s -m 120 "http://127.0.0.1:9902/base/sysutilTest/separateSnapshotFlowTimeList" -w " HTTP=%{http_code}\n"
sleep 2
echo "== suspicious keys =="
docker exec redis-single redis-cli --scan --pattern 'car_uspicious*' 2>/dev/null
echo -n "count="; docker exec redis-single redis-cli --scan --pattern 'car_uspicious*' 2>/dev/null | wc -l
echo -n "test suspicious key exists: "; docker exec redis-single redis-cli EXISTS 'car_uspicious20261225:赣A9T25T'
echo "== after keys =="
for pat in 'js_car_snapshot*' 'js_car_reerecords*' 'js_car_trail_fitting*' 'car_uspicious*'; do
  echo -n "$pat="; docker exec redis-single redis-cli --scan --pattern "$pat" 2>/dev/null | wc -l
done

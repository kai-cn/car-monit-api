#!/usr/bin/env bash
set -uo pipefail
echo "== set syncSuspiciousCar_time=0 =="
docker exec redis-single redis-cli --raw GET sys_config:syncSuspiciousCar_time > /tmp/old_star_time.txt
echo -n "old=["; cat /tmp/old_star_time.txt; echo "]"
docker exec redis-single redis-cli SET sys_config:syncSuspiciousCar_time '"0"' >/dev/null
echo "== trigger syncSuspiciousCar1 =="
curl -s -m 60 "http://127.0.0.1:9902/base/sysutilTest/syncSuspiciousCar1" -w " HTTP=%{http_code}\n"
for i in 1 2 3 4 5 6 7 8 9 10; do
  sleep 3
  snap=$(docker exec redis-single redis-cli --scan --pattern 'js_car_snapshot*' 2>/dev/null | wc -l)
  fee=$(docker exec redis-single redis-cli --scan --pattern 'js_car_reerecords*' 2>/dev/null | wc -l)
  fit=$(docker exec redis-single redis-cli --scan --pattern 'js_car_trail_fitting*' 2>/dev/null | wc -l)
  sus=$(docker exec redis-single redis-cli --scan --pattern 'car_uspicious*' 2>/dev/null | wc -l)
  echo "t=$((i*3))s snapshot=$snap fee=$fee fitting=$fit suspicious=$sus"
  if [ "$snap" -gt 0 ] || [ "$sus" -gt 0 ]; then break; fi
done
echo "== trigger separateSnapshotFlowTimeList =="
curl -s -m 120 "http://127.0.0.1:9902/base/sysutilTest/separateSnapshotFlowTimeList" -w " HTTP=%{http_code}\n"
sleep 2
docker exec redis-single redis-cli --scan --pattern 'car_uspicious*' 2>/dev/null | head -10
echo -n "suspicious keys = "; docker exec redis-single redis-cli --scan --pattern 'car_uspicious*' 2>/dev/null | wc -l
echo "== restore star time =="
OLD=$(cat /tmp/old_star_time.txt | tr -d '\r\n')
if [ -z "$OLD" ]; then docker exec redis-single redis-cli DEL sys_config:syncSuspiciousCar_time >/dev/null; echo "deleted temp config"; else docker exec redis-single redis-cli SET sys_config:syncSuspiciousCar_time "$OLD" >/dev/null; echo "restored=$OLD"; fi

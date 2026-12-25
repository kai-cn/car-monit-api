#!/usr/bin/env bash
# 核对 Flink 回放进程、消费位点、PG trailpoints 假设备残留与 Redis trail:live 键
set -uo pipefail
echo "== running flink job process =="
ps -ef | grep 'flink-trail-tools-1.0.0.jar job' | grep -v grep | sed 's/  */ /g'

echo "== consumer group offsets r1 =="
docker exec kafka4.4 /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server 127.0.0.1:9092 --describe --group flink-trail-wsl-20261225-r1 2>&1 | head -8

echo "== ZheFFBN8N trail points in PG (trailpoints is pg array literal; check gantrycapture substring) =="
docker exec -i cmt-pg18 psql -U postgres -d traffic -tAc \
  "select length(array_to_string(trailpoints, ',')), position('gantrycapture:' in array_to_string(trailpoints, ',')), position('gantry:' in array_to_string(trailpoints, ',')) from jl_data01.zdata_trail_fitting where envehicleid='浙FFBN8N' and extime >= '2026-12-24' limit 1"

echo "== rows with gantrycapture in trailpoints today =="
docker exec cmt-pg18 psql -U postgres -d traffic -tAc "select count(*) from jl_data01.zdata_trail_fitting where extime >= '2026-12-24' and array_to_string(trailpoints, ',') like '%gantrycapture:%'"

echo "== redis trail:live points check (single EVAL, no per-key docker exec) =="
docker exec -i redis-single redis-cli --raw EVAL "
local cur = '0'
local jsonKeys = 0
local activeKeys = 0
local fakeKeys = {}
repeat
  local r = redis.call('SCAN', cur, 'MATCH', 'trail:live:*', 'COUNT', 1000)
  cur = r[1]
  for _, k in ipairs(r[2]) do
    if string.sub(k, -7) == ':active' then
      activeKeys = activeKeys + 1
    else
      local v = redis.pcall('GET', k)
      if type(v) == 'string' and string.sub(v, 1, 1) == '{' then
        jsonKeys = jsonKeys + 1
        if string.find(v, 'gantrycapture:') then
          table.insert(fakeKeys, k)
        end
      end
    end
  end
until cur == '0'
return {'jsonKeys='..jsonKeys, 'activeKeys='..activeKeys, 'fakeJsonKeys='..#fakeKeys, table.concat(fakeKeys, ',')}
" 0

echo "== flink log summary =="
grep -c 'Completed checkpoint' /srv/car-monit/flink-deploy/flink-trail-job.log | sed 's/^/checkpoints=/'
grep -E 'JOB_READY|Completed checkpoint|ERROR|Exception' /srv/car-monit/flink-deploy/flink-trail-job.log | tail -5 | cut -c1-200

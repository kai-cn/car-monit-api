#!/usr/bin/env bash
set -uo pipefail
docker exec redis-single redis-cli --raw KEYS 'trail:live:plate:*:active' > /tmp/live_active_keys.txt
docker exec redis-single redis-cli --raw GET car_list_jc > /tmp/car_list_jc.json
docker exec cmt-pg18 psql -U postgres -d traffic -tAc "select car_no from carmonit.car_info" > /tmp/car_info_plates.txt
python3 - <<'PY'
import json, re
live = set()
for line in open('/tmp/live_active_keys.txt'):
    m = re.match(r'trail:live:plate:(.+):active', line.strip())
    if m: live.add(m.group(1))
jc = {x.get('carNo') for x in json.load(open('/tmp/car_list_jc.json'))}
ci = {x.strip() for x in open('/tmp/car_info_plates.txt') if x.strip()}
print('live active plates:', len(live))
print('car_list_jc:', len(jc), 'car_info:', len(ci))
print('jc ∩ live:', len(jc & live), sorted(jc & live)[:10])
print('car_info ∩ live:', len(ci & live), sorted(ci & live)[:10])
print('jc == car_info?', jc == ci, 'jc-car_info', len(jc-ci), 'car_info-jc', len(ci-jc))
PY

#!/usr/bin/env bash
set -uo pipefail
AK=$(docker exec redis-single redis-cli --raw KEYS 'trail:live:plate:浙FFBN8N:active' | head -1)
echo "active=$AK"
LV=$(docker exec redis-single redis-cli --raw GET "$AK")
echo "live=$LV"
docker exec redis-single redis-cli --raw GET "$LV" > /tmp/live_ff.json
python3 - <<'PY'
import json
d=json.load(open('/tmp/live_ff.json'))
print('plate',d.get('plateNumber'),'points',len(d.get('points',[])))
for s in d.get('points',[]):
    p=json.loads(s)
    print(p.get('stateType'), '|', p.get('locationCode'), '|', p.get('locationId'), '|', p.get('sectionCode'), '|', p.get('captureTime'), '| lon/lat', p.get('lon'), p.get('lat'))
PY

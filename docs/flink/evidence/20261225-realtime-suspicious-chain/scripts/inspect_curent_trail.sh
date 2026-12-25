#!/usr/bin/env bash
set -uo pipefail
docker exec redis-single redis-cli --raw GET 'car_curent_trail:浙FFBN8N' > /tmp/cur_ff.json
python3 - <<'PY'
import json
raw=open('/tmp/cur_ff.json').read()
d=json.loads(raw)
tr=d.get('tracks') or {}
tl=d.get('trailList') or []
print('@type:', d.get('@type'), 'trailUuid:', d.get('trailUuid'))
print('tracks: plateKey=%s flag=%s uuid=%s entry=%s exit=%s start=%s,%s end=%s,%s' % (
    tr.get('plateKey'), tr.get('flag'), tr.get('uuid'), tr.get('entollstationname'), tr.get('extollstationname'),
    tr.get('startLon'), tr.get('stratLat'), tr.get('endLon'), tr.get('endLat')))
print('trailList len:', len(tl))
for p in tl[:4]:
    print('  ', p.get('stateType'), p.get('captureTime'), p.get('locationCode'), 'devName=', p.get('devName'), 'lon/lat=', p.get('lon'), p.get('lat'), 'roadCode=', p.get('roadCode'))
print('non-empty lon/lat/devName:', sum(1 for p in tl if p.get('lon') is not None and p.get('lat') is not None), sum(1 for p in tl if p.get('devName')))
PY

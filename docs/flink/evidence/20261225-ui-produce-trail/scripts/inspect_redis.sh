#!/usr/bin/env bash
set -uo pipefail
echo "== key counts =="
for pat in 'trail:live:plate:*:active' 'trail:live:*' 'trail:*' 'car_curent_trail:*' 'car_history_trail:*' 'car_sync_time:*' 'car_uspicious*'; do
  n=$(docker exec redis-single redis-cli --scan --pattern "$pat" 2>/dev/null | wc -l)
  echo "$pat = $n"
done
echo "== car_list_jc / car_list =="
for k in car_list_jc car_list car_list_version; do
  echo -n "$k type="; docker exec redis-single redis-cli --raw TYPE "$k"
  echo -n "$k value_head="; docker exec redis-single redis-cli --raw GET "$k" | head -c 200; echo
done
echo "== active key -> live value sample =="
AK=$(docker exec redis-single redis-cli --raw KEYS 'trail:live:plate:*:active' | head -1)
echo "active_key=$AK"
LV=$(docker exec redis-single redis-cli --raw GET "$AK")
echo "live_key=$LV"
docker exec redis-single redis-cli --raw GET "$LV" > /tmp/live_val.json
head -c 1200 /tmp/live_val.json; echo
python3 - <<'PY'
import json
d=json.load(open('/tmp/live_val.json'))
print('keys:', list(d.keys()))
print('plate:', d.get('plateNumber'), 'version:', d.get('version'), 'pointCount:', d.get('pointCount'))
pts=d.get('points') or []
print('points len:', len(pts))
if pts:
    print('point0:', pts[0][:600])
    p=json.loads(pts[0])
    print('point0 keys:', list(p.keys()))
PY
echo "== car_curent_trail sample =="
CK=$(docker exec redis-single redis-cli --raw KEYS 'car_curent_trail:*' | head -1)
echo "key=$CK"
docker exec redis-single redis-cli --raw GET "$CK" | head -c 800; echo
echo "== car_uspicious keys sample =="
docker exec redis-single redis-cli --raw KEYS 'car_uspicious*' | head -5
echo "== car_list_jc plates =="
docker exec redis-single redis-cli --raw GET car_list_jc > /tmp/car_list_jc.json
python3 - <<'PY'
import json
d=json.load(open('/tmp/car_list_jc.json'))
print('car_list_jc len', len(d), 'sample', [x.get('carNo') for x in d[:5]])
PY

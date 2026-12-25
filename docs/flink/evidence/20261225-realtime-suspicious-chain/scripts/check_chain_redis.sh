#!/usr/bin/env bash
set -uo pipefail
docker exec redis-single redis-cli --raw GET car_list_jc > /tmp/clj.json
python3 - <<'PY'
import json
d=json.load(open('/tmp/clj.json'))
plates=[x.get('carNo') for x in d]
print('car_list_jc count', len(plates), 'contains test:', [p for p in ['浙FFBN8N','粤DGS16V','赣G35C0A'] if p in plates])
PY
echo -n "car_curent_trail keys = "; docker exec redis-single redis-cli --scan --pattern 'car_curent_trail:*' 2>/dev/null | wc -l
echo -n "car_curent_trail:浙FFBN8N exists = "; docker exec redis-single redis-cli EXISTS 'car_curent_trail:浙FFBN8N'
echo -n "car_curent_trail:粤DGS16V exists = "; docker exec redis-single redis-cli EXISTS 'car_curent_trail:粤DGS16V'
echo -n "car_curent_trail:赣G35C0A exists = "; docker exec redis-single redis-cli EXISTS 'car_curent_trail:赣G35C0A'

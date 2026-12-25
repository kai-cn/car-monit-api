#!/usr/bin/env bash
python3 - <<'PY'
import re, urllib.request
env = {}
for line in open('/srv/env/wsl-prod.env'):
    line = line.strip()
    if '=' in line and not line.startswith('#'):
        k, v = line.split('=', 1)
        env[k.strip()] = v.strip().strip('"').strip("'")
tok = env.get('TRAFFIC_INTERNAL_TOKEN') or env.get('TRAFFIC_API_INTERNAL_TOKEN') or ''
print('token_len', len(tok))
req = urllib.request.Request('http://127.0.0.1:9902/api/v1/bigscreen/warning/list?limit=5', headers={'X-Internal-Token': tok})
try:
    r = urllib.request.urlopen(req, timeout=15)
    print('status', r.status, r.read()[:300])
except Exception as e:
    body = e.read().decode() if hasattr(e, 'read') else str(e)
    print('err', body[:300])
PY

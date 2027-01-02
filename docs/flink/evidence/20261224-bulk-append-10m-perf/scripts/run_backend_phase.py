import json, time, urllib.request, urllib.error, urllib.parse, subprocess, os
from pathlib import Path

EV = os.environ.get('PERF_EV_DIR') or str(Path(__file__).resolve().parent.parent)
BE = os.environ.get('BE_BASE_URL', 'http://127.0.0.1:9989')
BE_USER = os.environ.get('BE_USER', 'admin')
BE_PASS = os.environ.get('BE_PASS', 'Admin@123')
PG_HOST = os.environ.get('PGHOST', '127.0.0.1')
PG_USER = os.environ.get('PGUSER', 'postgres')
PG_DB = os.environ.get('PGDATABASE', 'traffic')
env = dict(os.environ, PGPASSWORD=os.environ.get('PGPASSWORD', 'postgres'))

req = urllib.request.Request(BE + '/login', data=json.dumps({'username': BE_USER, 'password': BE_PASS}).encode(),
                             headers={'Content-Type': 'application/json'}, method='POST')
bearer = json.loads(urllib.request.urlopen(req, timeout=20).read().decode())['token']
cases = json.load(open(f'{EV}/cases.json'))['cases']


def pg(sql):
    return subprocess.check_output(['psql', '-h', PG_HOST, '-U', PG_USER, '-d', PG_DB, '-At', '-c', sql], env=env).decode().strip()


def http_get(path, params, timeout=30):
    q = urllib.parse.urlencode({k: v for k, v in params.items() if v not in (None, '')})
    r = urllib.request.Request(BE + path + '?' + q, headers={'Authorization': 'Bearer ' + bearer})
    t0 = time.monotonic()
    try:
        with urllib.request.urlopen(r, timeout=timeout) as resp:
            txt = resp.read().decode('utf-8')
            ms = round((time.monotonic() - t0) * 1000, 1)
            j = json.loads(txt)
            return {'wallMs': ms, 'httpStatus': resp.status, 'code': j.get('code'), 'msg': j.get('msg'),
                    'total': j.get('total'), 'rowsLen': len(j.get('rows') or []),
                    'totalMatchesGT': (j.get('total') == params.get('_gt')) if j.get('code') == 200 and '_gt' in params else None}
    except Exception as e:
        return {'wallMs': round((time.monotonic() - t0) * 1000, 1), 'error': str(e)}


def clean_pg():
    cond = (f"datname='{PG_DB}' and state='active' and pid<>pg_backend_pid() "
            "and now()-query_start > interval '20 seconds' "
            "and (query like '%ods_rt_szdn_snapshot_flow_addcode%' or query like '%ods_lwzxsfsj_fee_records_01%')")
    n = pg(f"select count(pid) from pg_stat_activity where {cond};")
    pgc = pg(f"select count(pg_cancel_backend(pid)) from pg_stat_activity where {cond};")
    return int(n or '0')


out = {'cases': []}
for c in cases:
    params = dict(c['httpParams'])
    params['pageNum'] = 1
    params['pageSize'] = 10
    runs = []
    for i in range(2):
        r = http_get(c['path'], params)
        if r.get('code') == 200:
            r['totalMatchesGT'] = (r.get('total') == c['groundTruthCount'])
        runs.append(r)
        print(c['key'], f'run{i+1}', r, flush=True)
        time.sleep(1)
    failed = any(r.get('code') != 200 for r in runs)
    cool = {}
    if failed:
        time.sleep(33)
        cool = {'lingeringPgBeforeCancel': clean_pg(), 'cooldownSec': 33}
        time.sleep(1)
    out['cases'].append({'key': c['key'], 'label': c['label'], 'groundTruthCount': c['groundTruthCount'],
                         'runs': runs, 'cooldown': cool})

# Rapid burst: 10 immediate sequential requests on snapshot S1
burst = []
s1 = cases[1]
for i in range(10):
    r = http_get(s1['path'], {'applyTime1': s1['httpParams']['applyTime1'],
                              'applyTime2': s1['httpParams']['applyTime2'], 'pageNum': 1, 'pageSize': 10})
    burst.append(r)
    print('BURST', i + 1, r, flush=True)
# Recovery probe after 32s (use fee F0 small window)
time.sleep(32)
rec = http_get('/base/feerecords/list', {'inApplyTime1': cases[5]['httpParams']['inApplyTime1'],
                                         'inApplyTime2': cases[5]['httpParams']['inApplyTime2'],
                                         'pageNum': 1, 'pageSize': 10})
print('AFTER_32S_RECOVERY_PROBE', rec, flush=True)
out['burst'] = burst
out['after32sRecoveryProbe'] = rec
json.dump(out, open(f'{EV}/backend-http-bench.json', 'w'), ensure_ascii=False, indent=2)

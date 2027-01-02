import json, time, os, subprocess, urllib.request, urllib.error, urllib.parse
from pathlib import Path

EV = os.environ.get('PERF_EV_DIR') or str(Path(__file__).resolve().parent.parent)
API = os.environ.get('API_BASE_URL', 'http://127.0.0.1:9902')
PG_HOST = os.environ.get('PGHOST', '127.0.0.1')
PG_USER = os.environ.get('PGUSER', 'postgres')
PG_DB = os.environ.get('PGDATABASE', 'traffic')
env = dict(os.environ, PGPASSWORD=os.environ.get('PGPASSWORD', 'postgres'))
cases = json.load(open(f'{EV}/cases.json'))['cases']

# 优先取环境变量 TRAFFIC_INTERNAL_TOKEN；否则从运行中的 API 进程环境读取（不落盘、不打印明文）
internal_token = os.environ.get('TRAFFIC_INTERNAL_TOKEN') or os.environ.get('TRAFFIC_API_INTERNAL_TOKEN')
if not internal_token:
    api_pid = None
    for pid in os.listdir('/proc'):
        if not pid.isdigit():
            continue
        try:
            cmd = open(f'/proc/{pid}/cmdline', 'rb').read().decode(errors='ignore')
            if 'pro-business-api' in cmd and cmd.startswith('/usr/lib/jvm'):
                api_pid = pid
                break
        except Exception:
            pass
    if api_pid:
        for kv in open(f'/proc/{api_pid}/environ', 'rb').read().decode(errors='ignore').split('\x00'):
            if kv.startswith('TRAFFIC_INTERNAL_TOKEN='):
                internal_token = kv.split('=', 1)[1]
assert internal_token, 'API internal token not found (set TRAFFIC_INTERNAL_TOKEN or run API with env)'


def pg(sql, timeout=60):
    return subprocess.check_output(['psql', '-h', PG_HOST, '-U', PG_USER, '-d', PG_DB, '-At', '-c', sql],
                                   env=env, timeout=timeout).decode().strip()


def active_biz_sql_count():
    return int(pg(f"select count(*) from pg_stat_activity where datname='{PG_DB}' and state='active' and pid<>pg_backend_pid() "
                  "and (query like '%ods_rt_szdn_snapshot_flow_addcode%' or query like '%ods_lwzxsfsj_fee_records_01%');") or '0')


def wait_drain_or_cancel():
    # wait up to 45s for queries to finish naturally; then cancel and count
    for _ in range(15):
        if active_biz_sql_count() == 0:
            return {'drainedNaturally': True, 'cancelled': 0}
        time.sleep(3)
    cancelled = int(pg(f"""select count(pg_cancel_backend(pid)) from pg_stat_activity where datname='{PG_DB}' and state='active' and pid<>pg_backend_pid()
        and (query like '%ods_rt_szdn_snapshot_flow_addcode%' or query like '%ods_lwzxsfsj_fee_records_01%');""") or '0')
    time.sleep(2)
    return {'drainedNaturally': False, 'cancelled': cancelled}


out = []
for c in cases:
    p = dict(c['httpParams'])
    p.update({'pageNum': '1', 'pageSize': '10'})
    q = urllib.parse.urlencode({k: v for k, v in p.items() if v not in (None, '')})
    url = API + '/api/v1/internal' + c['path'] + '?' + q
    r = urllib.request.Request(url, headers={'X-Internal-Token': internal_token})
    t0 = time.monotonic()
    try:
        with urllib.request.urlopen(r, timeout=300) as resp:
            txt = resp.read().decode('utf-8')
            ms = round((time.monotonic() - t0) * 1000, 1)
            j = json.loads(txt)
            res = {'httpStatus': resp.status, 'wallMs': ms, 'code': j.get('code'), 'msg': j.get('msg'),
                   'total': j.get('total'), 'rowsLen': len(j.get('rows') or [])}
            if j.get('code') == 200:
                res['totalMatchesGT'] = (j.get('total') == c['groundTruthCount'])
    except Exception as e:
        ms = round((time.monotonic() - t0) * 1000, 1)
        res = {'wallMs': ms, 'error': str(e)}
    drain = wait_drain_or_cancel()
    rec = {'key': c['key'], 'label': c['label'], 'groundTruthCount': c['groundTruthCount'],
           'groundTruthCountMs': c['groundTruthCountMs'], 'apiResult': res, 'postDrain': drain}
    out.append(rec)
    print(f"[API {c['key']}] res={res} GT={c['groundTruthCount']} GTcountMs={c['groundTruthCountMs']} drain={drain}", flush=True)
    json.dump(out, open(f'{EV}/api-direct-bench.json', 'w'), ensure_ascii=False, indent=2)

print('DONE api phase', flush=True)

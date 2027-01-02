#!/usr/bin/env python3
"""收尾：清理遗留慢查询、等待熔断器冷却、执行健康探测并记录终态。

输出：<EV>/final-db-state.json
"""
import json
import os
import subprocess
import time
import urllib.parse
import urllib.request
from pathlib import Path

EV = os.environ.get('PERF_EV_DIR') or str(Path(__file__).resolve().parent.parent)
BE = os.environ.get('BE_BASE_URL', 'http://127.0.0.1:9989')
BE_USER = os.environ.get('BE_USER', 'admin')
BE_PASS = os.environ.get('BE_PASS', 'Admin@123')
PG_HOST = os.environ.get('PGHOST', '127.0.0.1')
PG_USER = os.environ.get('PGUSER', 'postgres')
PG_DB = os.environ.get('PGDATABASE', 'traffic')
PG_ENV = dict(os.environ, PGPASSWORD=os.environ.get('PGPASSWORD', 'postgres'))
COOLDOWN = int(os.environ.get('COOLDOWN_SEC', '32'))


def pg(sql):
    return subprocess.check_output(['psql', '-h', PG_HOST, '-U', PG_USER, '-d', PG_DB, '-At', '-c', sql],
                                   env=PG_ENV).decode().strip()


def main():
    cancelled = int(pg("""select count(pg_cancel_backend(pid)) from pg_stat_activity
        where datname='traffic' and state='active' and pid<>pg_backend_pid()
        and now()-query_start > interval '15 seconds'
        and (query like '%ods_rt_szdn_snapshot_flow_addcode%' or query like '%ods_lwzxsfsj_fee_records_01%');""") or '0')
    print('cleanup cancelled lingering queries:', cancelled, flush=True)
    time.sleep(COOLDOWN)

    req = urllib.request.Request(BE + '/login',
                                 data=json.dumps({'username': BE_USER, 'password': BE_PASS}).encode(),
                                 headers={'Content-Type': 'application/json'}, method='POST')
    token = json.loads(urllib.request.urlopen(req, timeout=20).read().decode())['token']

    # 用 cases.json 中 F0（小窗口）做健康探测
    q = {'inApplyTime1': '2026-12-25 00:00:00', 'inApplyTime2': '2026-12-25 00:22:30',
         'pageNum': 1, 'pageSize': 10}
    try:
        cases = json.load(open(f'{EV}/cases.json'))['cases']
        f0 = next(x for x in cases if x['key'] == 'fee-F0-ui-default-day')
        q['inApplyTime1'] = f0['httpParams']['inApplyTime1']
        q['inApplyTime2'] = f0['httpParams']['inApplyTime2']
    except Exception as e:
        print('fallback to default fee window:', e)

    t0 = time.monotonic()
    r = urllib.request.urlopen(urllib.request.Request(BE + '/base/feerecords/list?' + urllib.parse.urlencode(q),
                                                      headers={'Authorization': 'Bearer ' + token}), timeout=30)
    body = json.loads(r.read().decode())
    wall_ms = round((time.monotonic() - t0) * 1000, 1)
    print('healthy closing probe:', wall_ms, body.get('code'), body.get('total'))

    final_db = {
        'snapCountNow': int(pg('select count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode')),
        'feeCountNow': int(pg('select count(*) from jl_data01.ods_lwzxsfsj_fee_records_01')),
        'closingBackendProbe': {'wallMs': wall_ms, 'code': body.get('code'), 'total': body.get('total')},
        'pgTotalConns': int(pg('select count(*) from pg_stat_activity')),
        'pgActiveConns': int(pg("select count(*) from pg_stat_activity where state='active'")),
        'note': 'closingBackendProbe code=200 证明清理后熔断器已恢复闭合',
    }
    ps = subprocess.check_output(['ps', '-eo', 'pid,args']).decode().splitlines()
    final_db['flinkJobAlive'] = any('flink-trail-tools' in l and ' job ' in l for l in ps)
    final_db['produceDaemonAlive'] = any('mode=produce' in l for l in ps)
    json.dump(final_db, open(f'{EV}/final-db-state.json', 'w'), ensure_ascii=False, indent=2)
    print(final_db)


if __name__ == '__main__':
    main()

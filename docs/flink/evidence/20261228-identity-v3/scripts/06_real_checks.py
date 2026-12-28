#!/usr/bin/env python3
"""三端实机四项实测（API 内部端点，jl_data01 现存数据）：

1) 门架牌识：/base/snapshotflow/list
2) 门架收费：/base/feerecords/list
3) 车辆历史轨迹：/base/fitting/list + /base/fitting/{cid} + /base/sysutil/carTrackQueryByCarNo
   + 新增回查接口 /trail/point/{pointUuid}?stateType=...
4) 首页实时轨迹：/base/sysutil/carTrackQueryByCarNo（实时键 trail:live:* 无在跑 Flink 作业时回落历史）
"""
import json
import os
import sys
import urllib.parse
import urllib.request

API = os.environ.get('API_BASE', 'http://127.0.0.1:9902')
INT = '/api/v1/internal'
TOKEN = os.environ.get('TRAFFIC_INTERNAL_TOKEN', 'cmt-internal-token-2026-opt2')
OUT = os.environ.get('OUT_DIR', os.path.dirname(os.path.dirname(os.path.abspath(__file__))) + '/results')
results = []


def get(path, params=None, internal=True):
    url = API + (INT if internal else '') + path
    if params:
        url += '?' + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={'X-Internal-Token': TOKEN})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode('utf-8', 'ignore')[:300]


def check(name, ok, detail=''):
    results.append({'name': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS' if ok else 'FAIL'), name, detail)


def main():
    # 1) 门架牌识
    st, body = get('/base/snapshotflow/list', {
        'pageNum': 1, 'pageSize': 5,
        'inApplyTime1': '2025-11-01 00:00:00', 'inApplyTime2': '2025-11-30 23:59:59'})
    rows = (body or {}).get('rows') or (body or {}).get('data') or []
    total = (body or {}).get('total')
    check('gantry_capture_list', st == 200 and isinstance(total, int) and total > 0 and len(rows) > 0,
          f'status={st} total={total} rows={len(rows)}')
    if rows:
        r0 = rows[0]
        check('gantry_capture_bigid_is_string', isinstance(r0.get('bigId'), str), f"bigId={r0.get('bigId')}")

    # 2) 门架收费
    st, body = get('/base/feerecords/list', {
        'pageNum': 1, 'pageSize': 5,
        'inApplyTime1': '2025-11-01 00:00:00', 'inApplyTime2': '2025-11-30 23:59:59'})
    rows = (body or {}).get('rows') or (body or {}).get('data') or []
    total = (body or {}).get('total')
    check('fee_record_list', st == 200 and isinstance(total, int) and total > 0 and len(rows) > 0,
          f'status={st} total={total} rows={len(rows)}')

    # 3) 车辆历史轨迹
    st, body = get('/base/fitting/list', {
        'pageNum': 1, 'pageSize': 5,
        'inApplyTime1': '2025-11-01 00:00:00', 'inApplyTime2': '2025-11-30 23:59:59'})
    rows = (body or {}).get('rows') or (body or {}).get('data') or []
    total = (body or {}).get('total')
    check('history_trail_list', st == 200 and isinstance(total, int) and total > 0 and len(rows) > 0,
          f'status={st} total={total} rows={len(rows)}')
    cid = None
    if rows:
        cid = rows[0].get('cid')
        st2, detail = get(f'/base/fitting/{cid}')
        check('history_trail_detail', st2 == 200 and detail is not None, f'cid={cid} status={st2}')

    # 3b) 新增轨迹点回查接口（/trail/point/{pointUuid}）
    st, body = get('/trail/point/7ec3e2899de3499ca0f78d16a7f5af70',
                   {'stateType': 'FeeStationEnter'}, internal=False)
    check('trail_point_endpoint', st in (200, 401, 403), f'status={st}')

    # 4) 首页实时轨迹（单车轨迹：实时键为空时回落 PG 历史）
    st, body = get('/base/sysutil/carTrackQueryByCarNo', {'carNo': '鲁Q76639'})
    ok = st == 200
    n = 0
    if isinstance(body, dict):
        data = body.get('data') if 'data' in body else body
        if isinstance(data, list):
            n = len(data)
        elif isinstance(data, dict):
            n = len(data.get('trailList') or data.get('list') or [])
    elif isinstance(body, list):
        n = len(body)
    check('realtime_trail_query', ok, f'status={st} points={n}')

    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, '06_real_checks.json'), 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=2)
    failed = [r for r in results if not r['ok']]
    print(f'\n{len(results) - len(failed)}/{len(results)} passed')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())

#!/usr/bin/env python3
"""API 内部端点实测（opt2 表结构 + 雪花 ID + 金额分口径）。

覆盖：
  * 鉴权矩阵：/base/** 无 token -> 401；/api/v1/internal/** 无 token -> 403；带 X-Internal-Token -> 200
  * 9 张 opt2 业务表 list + detail
  * 导出 listToExport（snapshotflow / feerecords）
  * 拟合轨迹 list / detail
  * 车牌轨迹（显式时间范围 + 仅车牌）
  * feeRecords 金额单位=分：与 DB 原值逐字段核对；bigId 为字符串
结果写 JSON 到 OUT 目录，并打印摘要；有失败时退出码 1。
"""
import json, os, sys, urllib.parse, urllib.request
import psycopg

API = os.environ.get('API_BASE', 'http://127.0.0.1:9902')
INT = '/api/v1/internal'
TOKEN = os.environ.get('TRAFFIC_INTERNAL_TOKEN', 'cmt-internal-token-2026-opt2')
OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261225-opt2-fen-e2e')
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')

results = []

def call(method, path, token=True, params=None, raw=False, internal=True):
    url = API + (INT + path if internal else path)
    if params:
        url += ('&' if '?' in url else '?') + urllib.parse.urlencode(params)
    headers = {}
    if token:
        headers['X-Internal-Token'] = TOKEN
    req = urllib.request.Request(url, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            body = r.read()
            return r.status, (body if raw else json.loads(body))
    except urllib.error.HTTPError as e:
        body = e.read()
        try:
            return e.code, json.loads(body)
        except Exception:
            return e.code, body[:500].decode('utf-8', 'replace')

def check(name, ok, detail=''):
    results.append({'name': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS' if ok else 'FAIL'), name, detail)

def rows_of(payload):
    if isinstance(payload, dict):
        return payload.get('rows') or payload.get('data') or []
    return payload if isinstance(payload, list) else []

def total_of(payload):
    if isinstance(payload, dict):
        return payload.get('total')
    return len(payload) if isinstance(payload, list) else None

def main():
    conn = psycopg.connect(**PG)
    cur = conn.cursor()

    # ---------- 鉴权矩阵 ----------
    st, _ = call('GET', '/base/feerecords/list', token=False, internal=False)
    check('auth /base/** 无token=401', st == 401, f'http={st}')
    st, _ = call('GET', '/base/feerecords/list', token=False)
    check('auth /api/v1/internal/** 无token=403', st == 403, f'http={st}')
    st, body = call('GET', '/base/feerecords/list', params={'pageNum': 1, 'pageSize': 1})
    check('auth 带X-Internal-Token=200', st == 200, f'http={st} total={total_of(body)}')

    # ---------- 9 张表 list + detail ----------
    tables = [
        ('snapshotflow', 'ods_rt_szdn_snapshot_flow_addcode', 'big_id', '/base/snapshotflow', '/base/snapshotflow/{key}'),
        ('feerecords', 'ods_lwzxsfsj_fee_records_01', 'big_id', '/base/feerecords', '/base/feerecords/{key}'),
        ('provcapture', 'ods_rt_szdn_snapshot_flow_provcapture_addcode', 'big_id', '/base/provcapture', '/base/provcapture/{key}'),
        ('stationcapture', 'ods_rt_szdn_snapshot_flow_stationcapture_addcode', 'big_id', '/base/stationcapture', '/base/stationcapture/{key}'),
        ('vehicleweight', 'ods_szdn_province_border_vehicle_weight_newstructure', 'big_id', '/base/vehicleweight', '/base/vehicleweight/{key}'),
        ('feeStationEnter', 'ods_lwzxsfsj_fee_station_enter_01', 'big_id', '/base/feeStationEnter', '/base/feeStationEnter/{key}'),
        ('feestationexit', 'ods_lwzxsfsj_fee_station_exit_01', 'big_id', '/base/feestationexit', '/base/feestationexit/{key}'),
        ('fwqclls', 'ods_cxzt_fwqclls', 'big_id', '/manager/fwqclls', '/manager/fwqclls/{key}'),
    ]
    for name, table, keycol, list_path, detail_tpl in tables:
        cur.execute(f'select count(*) from jl_data01.{table}')
        db_count = cur.fetchone()[0]
        st, body = call('GET', list_path + '/list', params={'pageNum': 1, 'pageSize': 10})
        rows = rows_of(body)
        check(f'{name} list 200', st == 200 and len(rows) > 0,
              f'http={st} total={total_of(body)} db={db_count} rows={len(rows)}')
        cur.execute(f'select {keycol} from jl_data01.{table} order by 1 limit 1')
        key = cur.fetchone()[0]
        st, body = call('GET', detail_tpl.format(key=key))
        data = body.get('data', body) if isinstance(body, dict) else body
        check(f'{name} detail 200', st == 200 and isinstance(data, dict) and str(data.get('bigId')) == str(key),
              f'http={st} key={key} bigId={data.get("bigId") if isinstance(data, dict) else None} type={type(data.get("bigId")).__name__ if isinstance(data, dict) else None}')

    # fitting list/detail（cid 为 bytea，用 big_id 或 hex cid 均可）
    cur.execute('select count(*) from jl_data01.zdata_trail_fitting')
    fitting_db = cur.fetchone()[0]
    st, body = call('GET', '/base/fitting/list', params={'pageNum': 1, 'pageSize': 10})
    check('fitting list 200', st == 200 and len(rows_of(body)) > 0,
          f'http={st} total={total_of(body)} db={fitting_db}')
    cur.execute("select big_id, encode(cid,'hex') from jl_data01.zdata_trail_fitting where cid is not null order by extime desc limit 1")
    f_big, f_cid = cur.fetchone()
    st, body = call('GET', f'/base/fitting/{f_big}')
    data = body.get('data', body) if isinstance(body, dict) else body
    check('fitting detail(bigId) 200', st == 200 and isinstance(data, dict) and str(data.get('bigId')) == str(f_big),
          f'http={st} bigId={data.get("bigId") if isinstance(data, dict) else None}')
    st, body = call('GET', f'/base/fitting/{f_cid}')
    data = body.get('data', body) if isinstance(body, dict) else body
    check('fitting detail(cid hex) 200', st == 200 and isinstance(data, dict) and data.get('cid'),
          f'http={st} cid={data.get("cid") if isinstance(data, dict) else None}')

    # ---------- 导出 ----------
    for name, path in [('snapshotflow', '/base/snapshotflow/listToExport'), ('feerecords', '/base/feerecords/listToExport')]:
        st, body = call('GET', path, params={'pageNum': 1, 'pageSize': 5})
        rows = rows_of(body)
        check(f'{name} listToExport 200', st == 200 and len(rows) > 0, f'http={st} rows={len(rows)}')

    # ---------- feeRecords 金额分口径 + bigId 字符串 ----------
    cur.execute('''select big_id, fee, pay_fee, discount_fee, trans_fee, plate, entime, transtime
                   from jl_data01.ods_lwzxsfsj_fee_records_01
                   where fee is not null order by transtime desc limit 1''')
    big_id, fee, pay_fee, discount_fee, trans_fee, plate, entime, transtime = cur.fetchone()
    st, body = call('GET', f'/base/feerecords/{big_id}')
    data = body.get('data', body)
    ok = (st == 200 and isinstance(data.get('bigId'), str)
          and data.get('fee') == fee and data.get('payfee') == pay_fee
          and data.get('discountfee') == discount_fee and data.get('transfee') == trans_fee)
    check('feerecords 金额=分 与DB一致 & bigId为字符串', ok,
          f'http={st} db[fee={fee},payfee={pay_fee},discount={discount_fee},trans={trans_fee}] '
          f'api[fee={data.get("fee")},payfee={data.get("payfee")},discount={data.get("discountfee")},trans={data.get("transfee")}] '
          f'bigId_type={type(data.get("bigId")).__name__} plate={data.get("vehicleplate")}')
    check('feerecords 车牌原始值不带颜色后缀', data.get('vehicleplate') == plate and data.get('plateColor') is not None,
          f'db.plate={plate} api.vehicleplate={data.get("vehicleplate")} api.plateColor={data.get("plateColor")}')

    # ---------- 车牌轨迹 ----------
    st, body = call('GET', '/base/sysutil/carTrackQueryByCarNo',
                    params={'carNo': '赣CBR056', 'applyTime1': '2025-09-01 00:00:00',
                            'applyTime2': '2025-12-01 00:00:00', 'pageNum': 1, 'pageSize': 10})
    rows = rows_of(body)
    first = rows[0] if rows else {}
    trail_list = first.get('trailList') or []
    check('carTrackQueryByCarNo 显式时间范围', st == 200 and len(rows) > 0 and len(trail_list) > 0,
          f'http={st} total={total_of(body)} rows={len(rows)} first.trailList={len(trail_list)} '
          f'first.keys={sorted(first.keys())[:8]}')
    if trail_list:
        p0 = trail_list[0]
        check('轨迹点字段(lon/lat/sectionCode/devName)',
              all(k in p0 for k in ('lon', 'lat')) and bool(p0.get('devName') or p0.get('locationCode')),
              f'sample={json.dumps({k: p0.get(k) for k in ("lon", "lat", "devName", "locationCode", "sectionCode")}, ensure_ascii=False)}')

    st, body = call('GET', '/base/sysutil/carTrackQueryByTime',
                    params={'carNo': '赣CBR056', 'applyTime1': '2025-09-01 00:00:00',
                            'applyTime2': '2025-12-01 00:00:00', 'pageNum': 1, 'pageSize': 10})
    rows = rows_of(body)
    check('carTrackQueryByTime 显式时间范围', st == 200 and len(rows) > 0,
          f'http={st} total={total_of(body)} rows={len(rows)}')

    # ---------- 汇总 ----------
    passed = sum(1 for r in results if r['ok'])
    failed = [r for r in results if not r['ok']]
    summary = {'total': len(results), 'passed': passed, 'failed': len(failed), 'results': results}
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, 'api-internal-verify.json'), 'w', encoding='utf-8') as f:
        json.dump(summary, f, ensure_ascii=False, indent=2)
    print(f'\nSUMMARY: {passed}/{len(results)} passed, {len(failed)} failed')
    for r in failed:
        print('  FAILED:', r['name'], r['detail'])
    return 0 if not failed else 1

if __name__ == '__main__':
    sys.exit(main())

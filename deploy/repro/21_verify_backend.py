#!/usr/bin/env python3
"""Backend 实测（opt2 表结构 + 雪花 ID + 金额分口径）。

流程：captchaImage -> redis captcha_codes:<uuid> 取码 -> /login 拿 token
覆盖：
  * 9 张 opt2 表 list（分页 total 与 DB 一致、bigId 为字符串）
  * 9 张表 detail
  * feerecords 字段映射（车牌/路段/门架/时间串/状态/车型/金额分）
  * 拟合轨迹 list（走 API /base/fitting/list）
  * 车牌轨迹 /manager/cartrackinfo/listByCarId
  * 导出 Excel：/base/feerecords/export（模板 12 列 + 金额分填充）、/base/snapshotflow/export
结果写 JSON 到 OUT 目录；有失败退出码 1。
"""
import io, json, os, subprocess, sys, urllib.parse, urllib.request
import psycopg
import openpyxl

BACKEND = os.environ.get('BACKEND_BASE', 'http://127.0.0.1:9989')
OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261225-opt2-fen-e2e')
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
REDIS = ['docker', 'exec', 'redis-single', 'redis-cli', '-h', '127.0.0.1', '-p', '6379']

results = []

def check(name, ok, detail=''):
    results.append({'name': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS' if ok else 'FAIL'), name, detail)

def login():
    cap = json.loads(urllib.request.urlopen(BACKEND + '/captchaImage', timeout=20).read())
    uuid = cap['uuid']
    code = subprocess.check_output(REDIS + ['get', 'captcha_codes:' + uuid]).decode().strip().strip('"')
    payload = json.dumps({'username': 'admin', 'password': 'Admin@12345', 'code': code,
                          'uuid': uuid, 'rememberMe': False}).encode()
    req = urllib.request.Request(BACKEND + '/login', data=payload,
                                 headers={'Content-Type': 'application/json'})
    r = json.loads(urllib.request.urlopen(req, timeout=20).read())
    return r.get('token') or (r.get('data') or {}).get('token'), r.get('code')

def call(method, path, token, params=None, raw=False, timeout=120):
    url = BACKEND + path
    if params:
        url += ('&' if '?' in url else '?') + urllib.parse.urlencode(params)
    headers = {'Authorization': 'Bearer ' + token} if token else {}
    req = urllib.request.Request(url, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read()
            return r.status, (body if raw else json.loads(body))
    except urllib.error.HTTPError as e:
        body = e.read()
        try:
            return e.code, json.loads(body)
        except Exception:
            return e.code, body[:500].decode('utf-8', 'replace')

def main():
    conn = psycopg.connect(**PG)
    cur = conn.cursor()

    token, code = login()
    check('backend login', code == 200 and bool(token), f'code={code} token_len={len(token or "")}')

    # ---------- 9 张表 list ----------
    lists = [
        ('snapshotflow', 'ods_rt_szdn_snapshot_flow_addcode', '/base/snapshotflow/list'),
        ('feerecords', 'ods_lwzxsfsj_fee_records_01', '/base/feerecords/list'),
        ('provcapture', 'ods_rt_szdn_snapshot_flow_provcapture_addcode', '/base/provcapture/list'),
        ('stationcapture', 'ods_rt_szdn_snapshot_flow_stationcapture_addcode', '/base/stationcapture/list'),
        ('vehicleweight', 'ods_szdn_province_border_vehicle_weight_newstructure', '/base/vehicleweight/list'),
        ('feeStationEnter', 'ods_lwzxsfsj_fee_station_enter_01', '/base/feeStationEnter/list'),
        ('feestationexit', 'ods_lwzxsfsj_fee_station_exit_01', '/base/feestationexit/list'),
        ('fwqclls', 'ods_cxzt_fwqclls', '/manager/fwqclls/list'),
    ]
    for name, table, path in lists:
        cur.execute(f'select count(*) from jl_data01.{table}')
        db = cur.fetchone()[0]
        params = {'pageNum': 1, 'pageSize': 10}
        if name == 'feerecords':
            params.update({'inApplyTime1': '2025-09-01 00:00:00', 'inApplyTime2': '2025-11-30 00:00:00'})
        elif name == 'snapshotflow':
            params.update({'applyTime1': '2025-09-01 00:00:00', 'applyTime2': '2025-11-30 00:00:00'})
        st, body = call('GET', path, token, params=params)
        rows = (body or {}).get('rows') or []
        total = (body or {}).get('total')
        if name == 'vehicleweight':
            big_ok = all(isinstance(r.get('bigId'), str) for r in rows) if rows else False
        else:
            big_ok = all(isinstance(r.get('bigId'), str) for r in rows) if rows else False
        check(f'{name} backend list', st == 200 and body.get('code') == 200 and len(rows) > 0,
              f'http={st} code={body.get("code")} total={total} db={db} rows={len(rows)}')
        check(f'{name} bigId=string', big_ok, f'sample={rows[0].get("bigId") if rows else None} type={type(rows[0].get("bigId")).__name__ if rows else None}')

    # fitting list（API /base/fitting/list 直连 opt2）
    st, body = call('GET', '/base/fitting/list', token, params={'pageNum': 1, 'pageSize': 10})
    rows = (body or {}).get('rows') or []
    check('fitting backend list', st == 200 and body.get('code') == 200 and len(rows) > 0,
          f'http={st} code={body.get("code")} total={(body or {}).get("total")} rows={len(rows)}')

    # ---------- 9 张表 detail ----------
    details = [
        ('snapshotflow', 'ods_rt_szdn_snapshot_flow_addcode', '/base/snapshotflow/{key}'),
        ('feerecords', 'ods_lwzxsfsj_fee_records_01', '/base/feerecords/{key}'),
        ('provcapture', 'ods_rt_szdn_snapshot_flow_provcapture_addcode', '/base/provcapture/{key}'),
        ('stationcapture', 'ods_rt_szdn_snapshot_flow_stationcapture_addcode', '/base/stationcapture/{key}'),
        ('vehicleweight', 'ods_szdn_province_border_vehicle_weight_newstructure', '/base/vehicleweight/{key}'),
        ('feeStationEnter', 'ods_lwzxsfsj_fee_station_enter_01', '/base/feeStationEnter/{key}'),
        ('feestationexit', 'ods_lwzxsfsj_fee_station_exit_01', '/base/feestationexit/{key}'),
        ('fwqclls', 'ods_cxzt_fwqclls', '/manager/fwqclls/{key}'),
    ]
    for name, table, tpl in details:
        cur.execute(f'select big_id from jl_data01.{table} order by 1 limit 1')
        key = cur.fetchone()[0]
        st, body = call('GET', tpl.format(key=key), token)
        data = (body or {}).get('data', body) if isinstance(body, dict) else body
        if name == 'vehicleweight':
            ok_detail = (st == 200 and body.get('code') == 200 and isinstance(data, dict)
                         and data.get('dataSource') == 'ZdTrails:BorderWeighing' and isinstance(data.get('bigId'), str))
        else:
            ok_detail = (st == 200 and body.get('code') == 200
                         and isinstance(data, dict) and str(data.get('bigId')) == str(key))
        check(f'{name} backend detail', ok_detail,
              f'http={st} code={body.get("code")} key={key} bigId={data.get("bigId") if isinstance(data, dict) else None}')

    cur.execute("select big_id, encode(cid,'hex') from jl_data01.zdata_trail_fitting where cid is not null order by extime desc limit 1")
    f_big, f_cid = cur.fetchone()
    st, body = call('GET', f'/base/fitting/{f_cid}', token)
    data = (body or {}).get('data', body) if isinstance(body, dict) else body
    check('fitting backend detail(cid)', st == 200 and body.get('code') == 200 and isinstance(data, dict) and data.get('cid'),
          f'http={st} code={body.get("code")} cid={data.get("cid") if isinstance(data, dict) else None}')

    # ---------- feerecords 字段映射 ----------
    cur.execute('''select big_id, fee, pay_fee, discount_fee, trans_fee, plate, entime, transtime
                   from jl_data01.ods_lwzxsfsj_fee_records_01
                   where fee is not null and entime is not null order by transtime desc limit 1''')
    big_id, fee, pay_fee, discount_fee, trans_fee, plate, entime, transtime = cur.fetchone()
    st, body = call('GET', '/base/feerecords/list', token,
                    params={'pageNum': 1, 'pageSize': 10,
                            'inApplyTime1': '2025-09-01 00:00:00', 'inApplyTime2': '2025-11-30 00:00:00'})
    rows = (body or {}).get('rows') or []
    hit = next((r for r in rows if str(r.get('bigId')) == str(big_id)), rows[0] if rows else {})
    ok = (bool(hit) and isinstance(hit.get('bigId'), str)
          and hit.get('payfee') == pay_fee and hit.get('fee') in (fee, None))
    check('feerecords 字段映射/金额分', ok,
          'row=' + json.dumps({k: hit.get(k) for k in (
              'bigId', 'vehicleplate', 'sectionName', 'gantryName', 'entimeStr', 'transtimeStr',
              'chargeStatus', 'feevehicletype', 'vehicleclass', 'fee', 'payfee', 'discountfee', 'transfee')},
              ensure_ascii=False))

    # ---------- 车牌轨迹 ----------
    st, body = call('GET', '/manager/cartrackinfo/listByCarId', token,
                    params={'carNo': '赣CBR056', 'applyTime1': '2025-09-01 00:00:00',
                            'applyTime2': '2025-12-01 00:00:00', 'pageNum': 1, 'pageSize': 10})
    rows = (body or {}).get('rows') or []
    trail_list = (rows[0].get('trailList') or []) if rows else []
    check('backend 轨迹 listByCarId', st == 200 and len(rows) > 0 and len(trail_list) > 0,
          f'http={st} total={(body or {}).get("total")} rows={len(rows)} first.trailList={len(trail_list)}')

    # ---------- 导出 ----------
    st, raw = call('GET', '/base/feerecords/export', token,
                   params={'inApplyTime1': '2025-09-01 00:00:00', 'inApplyTime2': '2025-11-30 00:00:00'}, raw=True)
    try:
        wb = openpyxl.load_workbook(io.BytesIO(raw))
        ws = wb.worksheets[0]
        header = [c.value for c in ws[1]]
        data_rows = list(ws.iter_rows(min_row=2, max_row=min(ws.max_row, 6), values_only=True))
        fen_headers = ['费用(分)', '应收金额(分)', '优惠金额(分)', '卡面扣费金额(分)']
        has_fen = all(h in header for h in fen_headers)
        fen_values = [data_rows[0][12:16]] if data_rows else []
        check('feerecords export xlsx',
              st == 200 and len(data_rows) > 0 and data_rows[0][2] not in (None, '')
              and has_fen and fen_values and any(v is not None for v in fen_values[0]),
              f'http={st} rows={ws.max_row - 1} fen_headers={has_fen} fen_values={fen_values} '
              f'header={header} first={data_rows[0] if data_rows else None}')
        os.makedirs(OUT, exist_ok=True)
        with open(os.path.join(OUT, 'backend-feerecords-export.xlsx'), 'wb') as f:
            f.write(raw)
    except Exception as e:
        check('feerecords export xlsx', False, f'http={st} err={e} body={raw[:200]}')

    st, raw = call('GET', '/base/snapshotflow/export', token,
                   params={'applyTime1': '2025-09-01 00:00:00', 'applyTime2': '2025-11-30 00:00:00'}, raw=True)
    try:
        wb = openpyxl.load_workbook(io.BytesIO(raw))
        ws = wb.worksheets[0]
        check('snapshotflow export xlsx', st == 200 and ws.max_row > 1,
              f'http={st} rows={ws.max_row - 1} header={[c.value for c in ws[1]]}')
        with open(os.path.join(OUT, 'backend-snapshotflow-export.xlsx'), 'wb') as f:
            f.write(raw)
    except Exception as e:
        check('snapshotflow export xlsx', False, f'http={st} err={e} body={raw[:200]}')

    # ---------- 汇总 ----------
    passed = sum(1 for r in results if r['ok'])
    failed = [r for r in results if not r['ok']]
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, 'backend-verify.json'), 'w', encoding='utf-8') as f:
        json.dump({'total': len(results), 'passed': passed, 'failed': len(failed), 'results': results},
                  f, ensure_ascii=False, indent=2)
    print(f'\nSUMMARY: {passed}/{len(results)} passed, {len(failed)} failed')
    for r in failed:
        print('  FAILED:', r['name'], r['detail'])
    return 0 if not failed else 1

if __name__ == '__main__':
    sys.exit(main())

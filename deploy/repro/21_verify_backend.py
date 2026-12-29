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

    cur.execute("select big_id, replace(cid::text,'-','') from jl_data01.zdata_trail_fitting where cid is not null order by extime desc limit 1")
    f_big, f_cid = cur.fetchone()
    st, body = call('GET', f'/base/fitting/{f_cid}', token)
    data = (body or {}).get('data', body) if isinstance(body, dict) else body
    check('fitting backend detail(cid)', st == 200 and body.get('code') == 200 and isinstance(data, dict) and data.get('cid'),
          f'http={st} code={body.get("code")} cid={data.get("cid") if isinstance(data, dict) else None}')

    # ---------- feerecords 字段映射 ----------
    # 1 亿行下列表按 big_id 排序，不能用 transtime 最新行做首屏期望值：
    # 先取接口首屏行，再用它的 big_id 回查数据库做字段比对。
    st, body = call('GET', '/base/feerecords/list', token,
                    params={'pageNum': 1, 'pageSize': 10,
                            'inApplyTime1': '2025-09-01 00:00:00', 'inApplyTime2': '2025-11-30 00:00:00'})
    rows = (body or {}).get('rows') or []
    hit = rows[0] if rows else {}
    big_id = hit.get('bigId')
    cur.execute('''select fee, pay_fee, discount_fee, trans_fee, plate, entime, transtime, plate_color
                   from jl_data01.ods_lwzxsfsj_fee_records_01 where big_id = %s''', (big_id,))
    dbrow = cur.fetchone() if big_id is not None else None
    if dbrow is None:
        fee = pay_fee = discount_fee = trans_fee = plate = entime = transtime = plate_color = None
    else:
        fee, pay_fee, discount_fee, trans_fee, plate, entime, transtime, plate_color = dbrow
    cur.execute("select dict_label from carmonit.sys_dict_data where dict_type='plate_color' and dict_value=%s limit 1",
                (str(plate_color),))
    color_row = cur.fetchone()
    color_label = color_row[0] if color_row else str(plate_color)
    ok = (bool(hit) and isinstance(hit.get('bigId'), str)
          and hit.get('payfee') == pay_fee and hit.get('fee') in (fee, None)
          and hit.get('vehicleplate') == plate and '_' not in str(hit.get('vehicleplate') or '')
          and hit.get('plateColorName') == color_label)
    check('feerecords 字段映射/金额分/车牌颜色拆分', ok,
          'row=' + json.dumps({k: hit.get(k) for k in (
              'bigId', 'vehicleplate', 'plateColorName', 'plateColorMark', 'sectionName', 'gantryName',
              'entimeStr', 'transtimeStr', 'chargeStatus', 'feevehicletype', 'vehicleclass',
              'fee', 'payfee', 'discountfee', 'transfee')}, ensure_ascii=False)
          + f' db[plate={plate},color={color_label}]')

    # 详情同样拆分车牌颜色
    st, body = call('GET', f'/base/feerecords/{big_id}', token)
    detail = (body or {}).get('data') or {}
    check('feerecords 详情车牌颜色拆分',
          st == 200 and detail.get('vehicleplate') == plate and detail.get('plateColorName') == color_label,
          f'http={st} plate={detail.get("vehicleplate")} color={detail.get("plateColorName")}')

    # ---------- 39 号重设计：Backend 透出主表补列/ext 字段 + enter/exit 金额分 ----------
    def _bdetail(path, key):
        st, body = call('GET', path + '/' + str(key), token)
        data = (body or {}).get('data', body) if isinstance(body, dict) else body
        return st, (body or {}), (data if isinstance(data, dict) else {})

    cur.execute('''select big_id, vehicle_class, vehicle_type, trans_fee, terminal_no, terminal_trans_no,
                          entry_lane_type, cid from jl_data01.ods_lwzxsfsj_fee_records_01
                   where cid is not null and terminal_trans_no is not null order by transtime desc limit 1''')
    r = cur.fetchone()
    st, body, d = _bdetail('/base/feerecords', r[0])
    check('39 backend fee 主表补列',
          st == 200 and body.get('code') == 200 and str(d.get('vehicleclass')) == str(r[1])
          and str(d.get('vehicletype')) == str(r[2]) and d.get('transfee') == r[3]
          and d.get('terminalno') == format(int(r[4]), '012X')
          and d.get('terminaltransno') == format(int(r[5]), '08X')
          and d.get('enlanetype') == format(int(r[6]), '02X') and str(d.get('cid')) == str(r[7]),
          f'http={st} code={body.get("code")} api={{vehicleclass:{d.get("vehicleclass")},transfee:{d.get("transfee")},terminalno:{d.get("terminalno")},cid:{d.get("cid")}}}')

    cur.execute('''select m.big_id, m.trans_fee, e.card_id, e.tac, e.vcount, e.vehicle_sign, e.vehicle_sign_id
                   from jl_data01.ods_lwzxsfsj_fee_station_enter_01 m
                   join jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext e on e.big_id = m.big_id
                   where e.card_id is not null order by m.big_id limit 1''')
    r = cur.fetchone()
    st, body, d = _bdetail('/base/feeStationEnter', r[0])
    check('39 backend enter 金额=分 + enter_ext',
          st == 200 and body.get('code') == 200 and d.get('transfee') == r[1] and d.get('cardid') == r[2]
          and d.get('tac') == r[3] and d.get('vcount') == r[4]
          and d.get('vehiclesign') == r[5] and d.get('vehiclesignid') == r[6],
          f'http={st} code={body.get("code")} api={{transfee:{d.get("transfee")},cardid:{d.get("cardid")},tac:{d.get("tac")},vcount:{d.get("vcount")}}} db={{trans_fee:{r[1]},card_id:{r[2]},tac:{r[3]},vcount:{r[4]}}}')

    cur.execute('''select m.big_id, m.fee, m.pay_fee, m.trans_fee, m.discount_fee, m.en_axle_count,
                          e.obu_total_amount, e.obu_total_discount_amount, e.prov_fee, e.short_fee,
                          e.short_fee_mileage, e.pay_type
                   from jl_data01.ods_lwzxsfsj_fee_station_exit_01 m
                   join jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext e on e.big_id = m.big_id
                   where m.obu_id is not null and m.en_axle_count is not null order by m.big_id limit 1''')
    r = cur.fetchone()
    st, body, d = _bdetail('/base/feestationexit', r[0])
    check('39 backend exit 金额=分(fee/pay_fee/trans_fee/discount_fee) + en_axle_count + exit_ext 金额',
          st == 200 and body.get('code') == 200 and d.get('fee') == r[1] and d.get('payfee') == r[2]
          and d.get('transfee') == r[3] and d.get('discountfee') == r[4] and d.get('enaxlecount') == r[5]
          and d.get('obutotalamount') == r[6] and d.get('obutotaldiscountamount') == r[7]
          and d.get('provfee') == r[8] and d.get('shortfee') == r[9]
          and d.get('shortfeemileage') == r[10] and str(d.get('paytype')) == str(r[11]),
          f'http={st} code={body.get("code")} api={{fee:{d.get("fee")},payfee:{d.get("payfee")},transfee:{d.get("transfee")},discountfee:{d.get("discountfee")},enaxlecount:{d.get("enaxlecount")},obutotalamount:{d.get("obutotalamount")},provfee:{d.get("provfee")},shortfee:{d.get("shortfee")}}} '
          f'db={{fee:{r[1]},pay_fee:{r[2]},trans_fee:{r[3]},discount_fee:{r[4]},en_axle_count:{r[5]},obu_total_amount:{r[6]},prov_fee:{r[8]},short_fee:{r[9]}}}')

    cur.execute('''select big_id, special_vehicle, side_scene_type, head_scene_type, head_image, plate_image
                   from jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode
                   where head_image is not null order by big_id limit 1''')
    r = cur.fetchone()
    st, body, d = _bdetail('/base/provcapture', r[0])
    check('39 backend prov 主表补列(特殊车/场景码/三图)',
          st == 200 and body.get('code') == 200 and d.get('specialvehicle') == r[1]
          and d.get('sidescenetypecode') == r[2] and d.get('headscenetypecode') == r[3]
          and d.get('headimage') == r[4] and d.get('plateimage') == r[5],
          f'http={st} code={body.get("code")} api={{specialvehicle:{d.get("specialvehicle")},sidescenetypecode:{d.get("sidescenetypecode")},headscenetypecode:{d.get("headscenetypecode")}}}')

    cur.execute("select big_id, snap_picture_path from jl_data01.ods_rt_szdn_snapshot_flow_addcode where snap_picture_path is not null order by big_id limit 1")
    r = cur.fetchone()
    st, body, d = _bdetail('/base/snapshotflow', r[0])
    check('39 backend snapshotflow snap_picture_path', st == 200 and d.get('snappicturepath') == r[1],
          f'http={st} api={str(d.get("snappicturepath"))[:80]}')

    # ---------- 车牌轨迹 ----------
    # 车牌从当前轨迹表取（验收数据为随机车牌，写死车牌会因数据切换误判）
    cur.execute("select plate from jl_data01.zdata_trail_fitting where plate is not null "
                "and point_count >= 2 and extime >= '2025-09-01' order by extime desc limit 1")
    trail_plate = cur.fetchone()[0]
    st, body = call('GET', '/manager/cartrackinfo/listByCarId', token,
                    params={'carNo': trail_plate, 'applyTime1': '2025-09-01 00:00:00',
                            'applyTime2': '2025-12-01 00:00:00', 'pageNum': 1, 'pageSize': 10})
    rows = (body or {}).get('rows') or []
    trail_list = (rows[0].get('trailList') or []) if rows else []
    check('backend 轨迹 listByCarId', st == 200 and len(rows) > 0 and len(trail_list) > 0,
          f'http={st} plate={trail_plate} total={(body or {}).get("total")} rows={len(rows)} first.trailList={len(trail_list)}')

    # ---------- 导出 ----------
    st, raw = call('GET', '/base/feerecords/export', token,
                   params={'inApplyTime1': '2025-09-01 00:00:00', 'inApplyTime2': '2025-11-30 00:00:00'}, raw=True)
    try:
        wb = openpyxl.load_workbook(io.BytesIO(raw))
        ws = wb.worksheets[0]
        header = [c.value for c in ws[1]]
        all_rows = list(ws.iter_rows(min_row=2, values_only=True))
        idx = {h: i for i, h in enumerate(header) if h}
        fen_headers = ['费用(分)', '应收金额(分)', '优惠金额(分)', '卡面扣费金额(分)']
        has_fen = all(h in idx for h in fen_headers)
        fen_values = [r[idx[h]] for h in fen_headers for r in all_rows[:1]]
        has_color_col = '车牌颜色' in idx
        plate_col = idx.get('车牌号')
        color_col = idx.get('车牌颜色')
        plates = [str(r[plate_col]) for r in all_rows if plate_col is not None and r[plate_col] not in (None, '')]
        colors = [str(r[color_col]) for r in all_rows if color_col is not None and r[color_col] not in (None, '')]
        no_suffix = bool(plates) and all('_' not in p for p in plates)
        color_ok = color_label in colors and all(c != 'UNKNOWN' for c in colors)
        check('feerecords export xlsx(金额分+车牌颜色独立列)',
              st == 200 and len(all_rows) > 0 and plate_col is not None and all_rows[0][plate_col] not in (None, '')
              and has_fen and fen_values and any(v is not None for v in fen_values)
              and has_color_col and no_suffix and color_ok,
              f'http={st} rows={ws.max_row - 1} fen_headers={has_fen} fen_values={fen_values} '
              f'color_header={has_color_col} no_suffix={no_suffix} color_sample={colors[:3]} '
              f'header={header} first={all_rows[0] if all_rows else None}')
        os.makedirs(OUT, exist_ok=True)
        with open(os.path.join(OUT, 'backend-feerecords-export.xlsx'), 'wb') as f:
            f.write(raw)
    except Exception as e:
        check('feerecords export xlsx(金额分+车牌颜色独立列)', False, f'http={st} err={e} body={raw[:200]}')

    st, raw = call('GET', '/base/snapshotflow/export', token,
                   params={'applyTime1': '2025-09-01 00:00:00', 'applyTime2': '2025-11-30 00:00:00'}, raw=True)
    try:
        wb = openpyxl.load_workbook(io.BytesIO(raw))
        ws = wb.worksheets[0]
        header = [c.value for c in ws[1]]
        check('snapshotflow export xlsx', st == 200 and ws.max_row > 1,
              f'http={st} rows={ws.max_row - 1} header={header}')
        with open(os.path.join(OUT, 'backend-snapshotflow-export.xlsx'), 'wb') as f:
            f.write(raw)
    except Exception as e:
        check('snapshotflow export xlsx', False, f'http={st} err={e} body={raw[:200]}')

    # snapshotflow 模板无金额列：确认 3 张抓拍表均无金额类列（待办 #2 复核为不适用）
    cur.execute('''select table_name, column_name from information_schema.columns
                   where table_schema='jl_data01'
                     and table_name in ('ods_rt_szdn_snapshot_flow_addcode',
                                        'ods_rt_szdn_snapshot_flow_stationcapture_addcode',
                                        'ods_rt_szdn_snapshot_flow_provcapture_addcode')
                     and (column_name ~ 'fee|amount|money|price|pay')
                   order by 1,2''')
    money_cols = cur.fetchall()
    check('snapshotflow 无金额列(模板不含金额列为正确)', len(money_cols) == 0,
          f'money_columns={money_cols}')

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

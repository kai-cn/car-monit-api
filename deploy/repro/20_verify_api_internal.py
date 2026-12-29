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
    cur.execute("select big_id, replace(cid::text,'-','') from jl_data01.zdata_trail_fitting where cid is not null order by extime desc limit 1")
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

    # ---------- 39 号重设计：主表补列 + ext 表字段透出 + enter/exit 金额分 ----------
    def _detail(path, key):
        st, body = call('GET', path + '/' + str(key))
        data = body.get('data', body) if isinstance(body, dict) else body
        return st, (data if isinstance(data, dict) else {})

    # feeRecords 主表补列 + fee_ext
    cur.execute('''select big_id, vehicle_class, vehicle_type, trans_fee, terminal_no, terminal_trans_no,
                          entry_lane_type, cid from jl_data01.ods_lwzxsfsj_fee_records_01
                   where cid is not null and terminal_trans_no is not null order by transtime desc limit 1''')
    r = cur.fetchone()
    st, d = _detail('/base/feerecords', r[0])
    exp_term = format(int(r[4]), '012X')
    exp_tterm = format(int(r[5]), '08X')
    exp_lane = format(int(r[6]), '02X')
    check('39 fee 主表补列(车种/车型/trans_fee/终端号/入口车道/cid)',
          st == 200 and str(d.get('vehicleclass')) == str(r[1]) and str(d.get('vehicletype')) == str(r[2])
          and d.get('transfee') == r[3] and d.get('terminalno') == exp_term
          and d.get('terminaltransno') == exp_tterm and d.get('enlanetype') == exp_lane
          and d.get('cid') == r[7],
          f'http={st} api={{vehicleclass:{d.get("vehicleclass")},vehicletype:{d.get("vehicletype")},transfee:{d.get("transfee")},'
          f'terminalno:{d.get("terminalno")},terminaltransno:{d.get("terminaltransno")},enlanetype:{d.get("enlanetype")},cid:{d.get("cid")}}} '
          f'db={{vehicleclass:{r[1]},vehicletype:{r[2]},trans_fee:{r[3]},terminal_no:{exp_term},terminal_trans_no:{exp_tterm},entry_lane_type:{exp_lane},cid:{r[7]}}}')
    cur.execute('''select e.big_id, e.balance_after, e.tac, e.discount_fee_group, e.obu_version
                   from jl_data01.ods_lwzxsfsj_fee_records_01_ext e where e.tac is not null order by e.big_id limit 1''')
    r = cur.fetchone()
    st, d = _detail('/base/feerecords', r[0])
    check('39 fee_ext 字段透出(balance_after/tac/discount_fee_group/obu_version)',
          st == 200 and d.get('balanceafter') == r[1] and d.get('tac') == r[2]
          and d.get('discountfeegroup') == r[3] and d.get('obuversion') == r[4],
          f'http={st} api={{balanceafter:{d.get("balanceafter")},tac:{d.get("tac")},discountfeegroup:{d.get("discountfeegroup")},obuversion:{d.get("obuversion")}}} '
          f'db={{balance_after:{r[1]},tac:{r[2]},discount_fee_group:{r[3]},obu_version:{r[4]}}}')

    # enter 金额分 + enter_ext
    cur.execute('''select m.big_id, m.trans_fee, e.card_id, e.tac, e.vcount, e.vehicle_sign, e.vehicle_sign_id,
                          e.electrical_percentage, e.special_type
                   from jl_data01.ods_lwzxsfsj_fee_station_enter_01 m
                   join jl_data01.ods_lwzxsfsj_fee_station_enter_01_ext e on e.big_id = m.big_id
                   where e.card_id is not null order by m.big_id limit 1''')
    r = cur.fetchone()
    st, d = _detail('/base/feeStationEnter', r[0])
    check('enter 金额=分(transfee) + enter_ext 透出',
          st == 200 and d.get('transfee') == r[1] and d.get('cardid') == r[2] and d.get('tac') == r[3]
          and d.get('vcount') == r[4] and d.get('vehiclesign') == r[5] and d.get('vehiclesignid') == r[6]
          and d.get('electricalpercentage') == r[7] and d.get('specialtype') == r[8],
          f'http={st} api={{transfee:{d.get("transfee")},cardid:{d.get("cardid")},tac:{d.get("tac")},vcount:{d.get("vcount")},vehiclesign:{d.get("vehiclesign")},electricalpercentage:{d.get("electricalpercentage")},specialtype:{d.get("specialtype")}}} '
          f'db={{trans_fee:{r[1]},card_id:{r[2]},tac:{r[3]},vcount:{r[4]},vehicle_sign:{r[5]},electrical_percentage:{r[7]},special_type:{r[8]}}}')

    # exit 金额分 + 主表补列 + exit_ext
    cur.execute('''select m.big_id, m.fee, m.pay_fee, m.trans_fee, m.discount_fee, m.en_axle_count, m.obu_id,
                          e.obu_total_amount, e.obu_total_discount_amount, e.prov_fee, e.short_fee,
                          e.short_fee_mileage, e.media_no, e.pay_type, e.identification
                   from jl_data01.ods_lwzxsfsj_fee_station_exit_01 m
                   join jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext e on e.big_id = m.big_id
                   where m.obu_id is not null and m.en_axle_count is not null order by m.big_id limit 1''')
    r = cur.fetchone()
    st, d = _detail('/base/feestationexit', r[0])
    cur.execute('select obu_sn from jl_data01.dim_obu where obu_id=%s', (r[6],))
    obu_sn = cur.fetchone()[0]
    check('exit 金额=分(fee/pay_fee/trans_fee/discount_fee) + 主表补列(en_axle_count/obu_id)',
          st == 200 and d.get('fee') == r[1] and d.get('payfee') == r[2] and d.get('transfee') == r[3]
          and d.get('discountfee') == r[4] and d.get('enaxlecount') == r[5] and d.get('obuid') == obu_sn,
          f'http={st} api={{fee:{d.get("fee")},payfee:{d.get("payfee")},transfee:{d.get("transfee")},discountfee:{d.get("discountfee")},enaxlecount:{d.get("enaxlecount")},obuid:{d.get("obuid")}}} '
          f'db={{fee:{r[1]},pay_fee:{r[2]},trans_fee:{r[3]},discount_fee:{r[4]},en_axle_count:{r[5]},obu_sn:{obu_sn}}}')
    check('exit_ext 金额分字段透出(obu_total_amount/obu_total_discount_amount/prov_fee/short_fee 等)',
          st == 200 and d.get('obutotalamount') == r[7] and d.get('obutotaldiscountamount') == r[8]
          and d.get('provfee') == r[9] and d.get('shortfee') == r[10] and d.get('shortfeemileage') == r[11]
          and d.get('mediano') == r[12] and str(d.get('paytype')) == str(r[13]) and str(d.get('identification')) == str(r[14]),
          f'http={st} api={{obutotalamount:{d.get("obutotalamount")},obutotaldiscountamount:{d.get("obutotaldiscountamount")},provfee:{d.get("provfee")},shortfee:{d.get("shortfee")},shortfeemileage:{d.get("shortfeemileage")},mediano:{d.get("mediano")},paytype:{d.get("paytype")},identification:{d.get("identification")}}} '
          f'db={{obu_total_amount:{r[7]},obu_total_discount_amount:{r[8]},prov_fee:{r[9]},short_fee:{r[10]},short_fee_mileage:{r[11]},media_no:{r[12]},pay_type:{r[13]},identification:{r[14]}}}')

    # prov 主表补列 + prov_ext + 场景码表反查
    cur.execute('''select m.big_id, m.special_vehicle, m.side_scene_type, m.head_scene_type,
                          m.head_image, m.plate_image, m.side_image, e.plate_image_width,
                          (select code_map.raw_value from jl_data01.opt2_code_map code_map where code_map.domain='side_scene_type' and code_map.code=m.side_scene_type limit 1),
                          (select code_map.raw_value from jl_data01.opt2_code_map code_map where code_map.domain='head_scene_type' and code_map.code=m.head_scene_type limit 1)
                   from jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode m
                   left join jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext e on e.big_id = m.big_id
                   where m.head_image is not null order by m.big_id limit 1''')
    r = cur.fetchone()
    st, d = _detail('/base/provcapture', r[0])
    check('39 prov 主表补列(特殊车/场景码+文本/三图) + prov_ext 图片宽度',
          st == 200 and d.get('specialvehicle') == r[1] and d.get('sidescenetypecode') == r[2]
          and d.get('headscenetypecode') == r[3] and d.get('headimage') == r[4]
          and d.get('plateimage') == r[5] and d.get('sideimage') == r[6]
          and d.get('plateimagewidth') == r[7] and d.get('sidescenetype') == r[8]
          and d.get('headscenetype') == r[9],
          f'http={st} api={{specialvehicle:{d.get("specialvehicle")},sidescenetypecode:{d.get("sidescenetypecode")},sidescenetype:{d.get("sidescenetype")},headscenetypecode:{d.get("headscenetypecode")},headscenetype:{d.get("headscenetype")},plateimagewidth:{d.get("plateimagewidth")}}} '
          f'db={{special_vehicle:{r[1]},side_scene_type:{r[2]},head_scene_type:{r[3]},sidescenetype:{r[8]},headscenetype:{r[9]},plate_image_width:{r[7]}}}')

    # weight 主表补列 weighing_images(jsonb) + addcode/station snap_picture_path
    cur.execute("select big_id, weighing_images::text from jl_data01.ods_szdn_province_border_vehicle_weight_newstructure where weighing_images is not null order by big_id limit 1")
    r = cur.fetchone()
    st, d = _detail('/base/vehicleweight', r[0])
    try:
        api_w = json.loads(d.get('weighingImagesArry')) if isinstance(d.get('weighingImagesArry'), str) else d.get('weighingImagesArry')
    except Exception:
        api_w = None
    check('39 weight 主表补列 weighing_images(jsonb) 透出',
          st == 200 and api_w == json.loads(r[1]),
          f'http={st} api_len={len(api_w) if isinstance(api_w, list) else api_w} db_len={len(json.loads(r[1]))}')
    for name, table, path in [('snapshotflow', 'ods_rt_szdn_snapshot_flow_addcode', '/base/snapshotflow'),
                              ('stationcapture', 'ods_rt_szdn_snapshot_flow_stationcapture_addcode', '/base/stationcapture')]:
        cur.execute(f"select big_id, snap_picture_path from jl_data01.{table} where snap_picture_path is not null order by big_id limit 1")
        r = cur.fetchone()
        st, d = _detail(path, r[0])
        check(f'39 {name} 主表补列 snap_picture_path', st == 200 and d.get('snappicturepath') == r[1],
              f'http={st} api={str(d.get("snappicturepath"))[:80]} db={str(r[1])[:80]}')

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

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""28_menu3_50m_bench.py — 去 dim（直连 ODS 字典）后 3 个业务菜单 50M 查询性能实测与 doc 57 对比。

3 个菜单（前端源码核实）：
  1. 门架牌识流水 views/base/snapshotflow -> /base/snapshotflow/list（t=ODS 主表，字典=ods_szdn_gantry/section/toll）
  2. 门架交易流水 views/base/feerecords   -> /base/feerecords/list（字典=ods_szdn_gantry/section/toll）
  3. 车辆历史轨迹 views/manager/routeinfo（listByCarByTime）-> Backend 9989 -> API /base/sysutil/carTrackQueryByCarNo
     （ES 未激活时走 carTrackQueryByCarNoLegacy -> getHistoryTrail -> zdata_trail_fitting + ods_szdn_toll，
       与 doc 57 的 trackByCarNo_* 用例完全同路径）；另附 /base/fitting/list 车牌模糊 LIKE 用例（B 组 pg_trgm 覆盖）。

用法：
  TAG=A_opt3_idx OUT_DIR=/path/to/out python3 deploy/repro/opt3/28_menu3_50m_bench.py
  可选：RUN_EXPORT=1（跑 1 万行导出）、SKIP_COLD=1（跳过 PG 重启冷态）、RUN_BACKEND=1（额外跑 backend 9989 JWT 列表）
对比汇总：
  python3 deploy/repro/opt3/28_menu3_50m_bench.py --compare <A.json> <B.json> <out.md>
"""
import json
import os
import statistics
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import psycopg

API = os.environ.get('API_BASE', 'http://127.0.0.1:9902')
BACKEND = os.environ.get('BACKEND_BASE', 'http://127.0.0.1:9989')
TOKEN = os.environ.get('TRAFFIC_INTERNAL_TOKEN', 'cmt-internal-token-2026-opt2')
TAG = os.environ.get('TAG', 'run')
OUT = os.environ.get('OUT_DIR', f'/workspace/car-monit-api/docs/flink/evidence/20261231-opt3-10m-50m/perf-{TAG}')
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
REDIS = ['docker', 'exec', 'redis-single', 'redis-cli', '-h', '127.0.0.1', '-p', '6379']
T0 = '2025-09-01 00:00:00'
T1 = '2025-11-30 23:59:59'
W7_0, W7_1 = '2025-11-24 00:00:00', '2025-11-30 23:59:59'
D0, D1 = '2025-10-15 00:00:00', '2025-10-15 23:59:59'

# doc 57 报告原文 50M 优化后指标（沙箱 5 vCPU / shared_buffers=3GB）
DOC57_50M = {
    'snapshot_time_90d': {'cold': 14.390, 'warm': 3.170},
    'snapshot_plate_90d': {'cold': 0.048, 'warm': 0.017},
    'snapshot_typ_gantry_section_90d': {'cold': 0.166, 'warm': 0.040},
    'fee_time_90d': {'cold': 15.371, 'warm': 4.728},
    'fee_plate_90d': {'cold': 0.057, 'warm': 0.019},
    'fee_typ_gantry_section_90d': {'cold': 0.162, 'warm': 0.031},
    'fee_gantry_platecolor_tradetype_90d': {'warm': 0.249},
    'fitting_time_7d': {'cold': 1.847, 'warm': 0.333},
    'fitting_envehicleid_like_90d': {'cold': 0.138, 'warm': 0.022},
    'trackByCarNo_plate_90d': {'cold': 0.635, 'warm': 0.173},
    'fitting_envehicleid_like_7d': {'warm': 0.020},
}

LOG_LINES = []


def log(msg):
    line = f"[{time.strftime('%H:%M:%S')}] {msg}"
    print(line, flush=True)
    LOG_LINES.append(line)


def save_json(name, obj):
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, name), 'w', encoding='utf-8') as f:
        json.dump(obj, f, ensure_ascii=False, indent=2)


def api_call(path, params, timeout=600):
    url = API + '/api/v1/internal' + path + '?' + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={'X-Internal-Token': TOKEN})
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read()
            return r.status, json.loads(body), time.time() - t
    except urllib.error.HTTPError as e:
        return e.code, e.read()[:400].decode('utf-8', 'replace'), time.time() - t
    except Exception as e:
        return -1, str(e), time.time() - t


def backend_call(method, path, token, params=None, timeout=300):
    url = BACKEND + path
    if params:
        url += ('&' if '?' in url else '?') + urllib.parse.urlencode(params)
    headers = {'Authorization': 'Bearer ' + token} if token else {}
    req = urllib.request.Request(url, headers=headers, method=method)
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read()), time.time() - t
    except urllib.error.HTTPError as e:
        return e.code, e.read()[:400].decode('utf-8', 'replace'), time.time() - t
    except Exception as e:
        return -1, str(e), time.time() - t


def backend_login():
    cap = json.loads(urllib.request.urlopen(BACKEND + '/captchaImage', timeout=20).read())
    uuid = cap['uuid']
    code = subprocess.check_output(REDIS + ['get', 'captcha_codes:' + uuid]).decode().strip().strip('"')
    payload = json.dumps({'username': 'admin', 'password': 'Admin@12345', 'code': code,
                          'uuid': uuid, 'rememberMe': False}).encode()
    req = urllib.request.Request(BACKEND + '/login', data=payload,
                                 headers={'Content-Type': 'application/json'})
    r = json.loads(urllib.request.urlopen(req, timeout=20).read())
    return r.get('token') or (r.get('data') or {}).get('token')


def pg_restart():
    t = time.time()
    subprocess.run(['docker', 'restart', 'cmt-pg18'], check=True, stdout=subprocess.DEVNULL)
    env = dict(os.environ, PGPASSWORD=PG['password'])
    for _ in range(150):
        p = subprocess.run(['psql', '-h', PG['host'], '-p', str(PG['port']), '-U', PG['user'],
                            '-d', PG['dbname'], '-tAc', 'select 1'],
                           env=env, capture_output=True, text=True)
        if p.returncode == 0:
            time.sleep(2)
            return round(time.time() - t, 2)
        time.sleep(1)
    raise RuntimeError('pg not ready after restart')


def api_case(name, path, params, cold=False, warm_runs=3):
    rec = {'name': name, 'endpoint': path, 'params': params, 'runs': []}
    if cold:
        rec['pg_restart_seconds'] = pg_restart()
        st, body, dt = api_call(path, params)
        if st != 200:
            time.sleep(1)
            st, body, dt = api_call(path, params)
        rec['cold'] = {'http': st, 'seconds': round(dt, 3),
                       'total': body.get('total') if isinstance(body, dict) else None,
                       'rows': len(body.get('rows') or []) if isinstance(body, dict) else None}
        log(f"  [cold] {name}: http={st} {dt:.3f}s total={rec['cold']['total']}")
    for i in range(warm_runs):
        st, body, dt = api_call(path, params)
        rec['runs'].append({'http': st, 'seconds': round(dt, 3),
                            'total': body.get('total') if isinstance(body, dict) else None,
                            'rows': len(body.get('rows') or []) if isinstance(body, dict) else None})
        if st != 200 or not isinstance(body, dict):
            rec['error'] = str(body)[:300]
    times = [r['seconds'] for r in rec['runs'] if r['http'] == 200]
    if times:
        rec['warm_median_seconds'] = round(statistics.median(times), 3)
    zero_totals = [r for r in rec['runs'] if r.get('total') == 0]
    if zero_totals:
        rec['warn_zero_total'] = True
        log(f"  [WARN] {name}: total=0，请核查过滤参数/样本是否命中数据")
        rec['warm_min_seconds'] = round(min(times), 3)
        log(f"  [warm] {name}: median={rec['warm_median_seconds']:.3f}s total={rec['runs'][-1]['total']}")
    return rec


def discover_ods_samples(cur):
    cache_path = os.environ.get('DISC_CACHE') or os.path.join(OUT, 'discover-cache-ods.json')
    if os.path.exists(cache_path):
        return json.load(open(cache_path, encoding='utf-8'))
    log('=== S. 去 dim（ODS 字典）数据画像与样本自动发现 ===')
    cur.execute("SET statement_timeout = '180s'")
    counts, ranges = {}, {}
    for key, tbl, tcol in [('snapshot', 'ods_rt_szdn_snapshot_flow_addcode', 'snapshottime'),
                           ('fee', 'ods_lwzxsfsj_fee_records_01', 'transtime'),
                           ('fee_ext', 'ods_lwzxsfsj_fee_records_01_ext', None),
                           ('trail', 'zdata_trail_fitting', 'extime')]:
        t0 = time.time()
        if tcol:
            cur.execute(f'select count(*), min({tcol}), max({tcol}) from jl_data01.{tbl}')
            c, mn, mx = cur.fetchone()
            ranges[key] = [str(mn), str(mx)]
        else:
            cur.execute(f'select count(*) from jl_data01.{tbl}')
            c = cur.fetchone()[0]
        counts[key] = c
        log(f"  {key}: count={c} range={ranges.get(key)} ({time.time()-t0:.1f}s)")

    cur.execute('''
        SELECT s.gantry_id, dg.gantry_code, ds.id, ds.section_code, ds.section_name, count(*) c
        FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode s
        JOIN jl_data01.ods_szdn_gantry dg ON dg.id = s.gantry_id
        LEFT JOIN jl_data01.ods_szdn_section ds ON ds.section_code = dg.section_code
        WHERE s.snapshottime >= '2025-11-15 08:00:00' AND s.snapshottime < '2025-11-15 09:00:00'
        GROUP BY 1,2,3,4,5 ORDER BY 6 DESC LIMIT 40''')
    ranks = cur.fetchall()
    if len(ranks) < 5:
        log('  1h 门架窗口样本不足，回退到 24h 窗口')
        cur.execute('''
            SELECT s.gantry_id, dg.gantry_code, ds.id, ds.section_code, ds.section_name, count(*) c
            FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode s
            JOIN jl_data01.ods_szdn_gantry dg ON dg.id = s.gantry_id
            LEFT JOIN jl_data01.ods_szdn_section ds ON ds.section_code = dg.section_code
            WHERE s.snapshottime >= '2025-11-14 00:00:00' AND s.snapshottime < '2025-11-16 00:00:00'
            GROUP BY 1,2,3,4,5 ORDER BY 6 DESC LIMIT 40''')
        ranks = cur.fetchall()
    if not ranks:
        raise RuntimeError('ODS 样本发现失败：snapshot 在目标时间窗无匹配门架数据')
    hot_g = ranks[0]
    typ_g = ranks[min(20, len(ranks) - 1)]

    def ginfo(g):
        return {'gantry_id': g[0], 'gantry_code': g[1], 'section_id': g[2],
                'section_code': g[3], 'section_name': g[4], 'hour_count': g[5]}

    hot, typ = ginfo(hot_g), ginfo(typ_g)
    log(f"  热门门架={hot}")
    log(f"  典型门架={typ}")

    cur.execute('''SELECT plate_color, car_type FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
                   WHERE gantry_id=%s AND snapshottime>=%s AND snapshottime<=%s
                     AND plate_color IS NOT NULL AND car_type IS NOT NULL
                   LIMIT 50''', (typ['gantry_id'], T0, T1))
    pc_rows = cur.fetchall()
    pc, ct = pc_rows[0] if pc_rows else (None, None)

    cur.execute('''SELECT plate, count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
                   WHERE gantry_id=%s AND snapshottime>=%s AND snapshottime<=%s
                   GROUP BY plate ORDER BY 2 DESC LIMIT 5''', (typ['gantry_id'], W7_0, W7_1))
    top_plates = [r[0] for r in cur.fetchall()]
    plate = top_plates[min(2, len(top_plates) - 1)] if top_plates else None
    plate2 = top_plates[-1] if top_plates else None

    from collections import Counter
    try:
        cur.execute('''SELECT plate, count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01
                       WHERE gantry_id=%s AND transtime>=%s AND transtime<=%s
                       GROUP BY plate ORDER BY 2 DESC LIMIT 5''', (typ['gantry_id'], W7_0, W7_1))
        fee_plates = [r[0] for r in cur.fetchall()]
    except Exception as e:
        log(f'  fee 门架7d车牌聚合超时/异常，回退时间索引最近3万行采样: {str(e)[:120]}')
        cur.execute('''SELECT plate FROM jl_data01.ods_lwzxsfsj_fee_records_01
                       WHERE transtime >= '2025-11-30 00:00:00' AND transtime <= '2025-11-30 23:59:59'
                       LIMIT 30000''')
        fee_plates = [r[0] for r in Counter(row[0] for row in cur.fetchall() if r[0]).most_common(5)]
    fee_plate = fee_plates[0] if fee_plates else plate

    cur.execute('''SELECT plate_color, trade_type FROM jl_data01.ods_lwzxsfsj_fee_records_01
                   WHERE gantry_id=%s AND transtime>=%s AND transtime<=%s
                     AND plate_color IS NOT NULL AND trade_type IS NOT NULL
                   LIMIT 50''', (typ['gantry_id'], T0, T1))
    f_rows = cur.fetchall()
    fpc, ftt = f_rows[0] if f_rows else (None, None)

    plate_trail = plate
    row = None
    if plate:
        cur.execute('''SELECT replace(t.cid::text, '-', ''), dt.toll_code
                       FROM jl_data01.zdata_trail_fitting t
                       JOIN jl_data01.ods_szdn_toll dt ON dt.id = t.en_station_id
                       WHERE t.plate=%s AND t.extime>=%s AND t.extime<=%s LIMIT 1''',
                    (plate, T0, T1))
        row = cur.fetchone()
    if row is None:
        # 从 1 小时时间窗内找一条有车行轨迹车牌
        cur.execute('''SELECT t.plate, replace(t.cid::text, '-', ''), dt.toll_code
                       FROM jl_data01.zdata_trail_fitting t
                       JOIN jl_data01.ods_szdn_toll dt ON dt.id = t.en_station_id
                       WHERE t.extime>=%s AND t.extime<%s LIMIT 5''',
                    ('2025-10-15 00:00:00', '2025-10-15 01:00:00'))
        r5 = cur.fetchall()
        if r5:
            plate_trail, cid_h, toll_code = r5[0]
            row = (cid_h, toll_code)
    cid_hex, toll_code = (row[0], row[1]) if row else (None, None)

    samples = {
        'trail_plate': plate_trail, 'hot_gantry': hot, 'typical_gantry': typ,
        'snapshot_plate_color': pc, 'snapshot_car_type': ct,
        'plate': plate, 'plate2': plate2, 'plates_at_typical_top5': top_plates,
        'fee_plate': fee_plate, 'fee_plates_top5': fee_plates,
        'fee_plate_color': str(fpc) if fpc is not None else None,
        'fee_trade_type': str(ftt) if ftt is not None else None,
        'trail_sample_cid': cid_hex, 'trail_entoll_code': toll_code,
    }
    obj = {'counts': counts, 'ranges': ranges, 'samples': samples}
    json.dump(obj, open(cache_path, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
    return obj


def explain_sql(sql_text, label):
    plan, exec_ms, analyze_used = None, None, True
    for attempt in (1, 2):
        conn = psycopg.connect(**PG)
        try:
            conn.autocommit = True
            cur = conn.cursor()
            cur.execute('SET statement_timeout = %s' if False else "SET statement_timeout = '120s'")
            cur.execute('SET max_parallel_workers_per_gather = 0')
            prefix = 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' if attempt == 1 else 'EXPLAIN (COSTS, BUFFERS, FORMAT JSON) '
            analyze_used = (attempt == 1)
            cur.execute(prefix + sql_text)
            plan = cur.fetchone()[0][0]
            break
        except Exception as e:
            log(f"[EXPLAIN] {label} attempt={attempt} 异常: {type(e).__name__}: {str(e)[:160]}")
            if attempt == 2:
                return {'label': label, 'error': str(e)[:300], 'has_dim_table': None}
        finally:
            conn.close()
    try:
        raw = json.dumps(plan, ensure_ascii=False)
        node = plan
        if isinstance(plan, list):
            node = plan[0]
            exec_ms = node.get('Execution Time')
        # 去 dim 证据：计划中不得出现 dim_ 表扫描
        has_dim = 'dim_' in raw
        idx_nodes = set()
        def walk(n):
            if isinstance(n, dict):
                if n.get('Index Name'):
                    idx_nodes.add(n['Index Name'])
                for v in n.values():
                    walk(v)
            elif isinstance(n, list):
                for v in n:
                    walk(v)
        walk(plan)
        tables = sorted({t for t in ['ods_szdn_gantry', 'ods_szdn_section', 'ods_szdn_toll',
                                     'ods_rt_szdn_snapshot_flow_addcode', 'ods_lwzxsfsj_fee_records_01',
                                     'zdata_trail_fitting'] if t in raw})
        log(f"[EXPLAIN] {label}: exec={exec_ms}ms has_dim_table={has_dim} tables={tables}")
        return {'label': label, 'analyze': analyze_used, 'execution_ms': exec_ms, 'has_dim_table': has_dim,
                'indexes_used': sorted(idx_nodes),
                'ods_tables_in_plan': tables, 'plan': plan}
    except Exception as e:
        return {'label': label, 'error': str(e)[:300]}


def main():
    skip_cold = os.environ.get('SKIP_COLD', '0') == '1'
    run_export = os.environ.get('RUN_EXPORT', '0') == '1'
    run_backend = os.environ.get('RUN_BACKEND', '0') == '1'
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    results = {'tag': TAG, 'started_at': time.strftime('%F %T'),
               'env_note': '4 vCPU cgroup / 8GiB cgroup / PG shared_buffers=1536MB / max_parallel_workers_per_gather=0；对比 doc 57 为 5 vCPU / shared_buffers=3GB'}

    conn = psycopg.connect(**PG)
    conn.autocommit = True
    cur = conn.cursor()
    cur.execute('SET statement_timeout = 0')
    disc = discover_ods_samples(cur)
    results['data_counts'] = disc['counts']
    results['data_time_ranges'] = disc['ranges']
    results['samples'] = disc['samples']
    s = disc['samples']
    conn.close()

    G_TYP = s['typical_gantry']['gantry_code']
    SEC_TYP = s['typical_gantry']['section_code']
    PLATE = s['plate']
    FPLATE = s.get('fee_plate') or PLATE
    PLATE_FRAG = (s['trail_plate'] or '')[-4:]
    PC = s['snapshot_plate_color']
    CT = s['snapshot_car_type']
    VPC = s['fee_plate_color']
    VTT = s['fee_trade_type']

    log('=== A. API 3 菜单列表实测（/api/v1/internal）===')
    snap_base = {'pageNum': 1, 'pageSize': 10, 'applyTime1': T0, 'applyTime2': T1}
    fee_base = {'pageNum': 1, 'pageSize': 10, 'inApplyTime1': T0, 'inApplyTime2': T1}
    cases = [
        ('snapshot_time_90d', '/base/snapshotflow/list', dict(snap_base), True, 3),
        ('snapshot_plate_90d', '/base/snapshotflow/list', {**snap_base, 'platenumber': PLATE}, True, 3),
        ('snapshot_typ_gantry_section_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, True, 3),
        ('snapshot_gantry_platecolor_cartype_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP,
          'platecolorcode': PC, 'cartypecode': CT}, False, 3),
        ('fee_time_90d', '/base/feerecords/list', dict(fee_base), True, 3),
        ('fee_plate_90d', '/base/feerecords/list', {**fee_base, 'vehicleplate': FPLATE}, True, 3),
        ('fee_typ_gantry_section_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, True, 3),
        ('fee_gantry_platecolor_tradetype_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP,
          'plateColor': VPC, 'tradetype': VTT}, False, 3),
        ('trackByCarNo_plate_90d', '/base/sysutil/carTrackQueryByCarNo',
         {'pageNum': 1, 'pageSize': 10, 'carNo': s['trail_plate'],
          'applyTime1': T0, 'applyTime2': T1}, True, 3),
        ('trackByCarNo_plate_7d', '/base/sysutil/carTrackQueryByCarNo',
         {'pageNum': 1, 'pageSize': 10, 'carNo': s['trail_plate'],
          'applyTime1': W7_0, 'applyTime2': W7_1}, False, 3),
        ('fitting_time_7d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'startTime': W7_0, 'endTime': W7_1}, True, 3),
        ('fitting_envehicleid_like_90d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'envehicleid': s['trail_plate'],
          'startTime': T0, 'endTime': T1}, True, 3),
        ('fitting_envehicleid_like_7d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'envehicleid': s['trail_plate'],
          'startTime': W7_0, 'endTime': W7_1}, False, 3),
        ('fitting_envehicleid_likefrag_90d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'envehicleid': PLATE_FRAG,
          'startTime': T0, 'endTime': T1}, True, 3),
        ('fitting_envehicleid_likefrag_7d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'envehicleid': PLATE_FRAG,
          'startTime': W7_0, 'endTime': W7_1}, False, 3),
    ]
    api_res = []
    for name, path, params, cold, wr in cases:
        api_res.append(api_case(name, path, params, cold=(cold and not skip_cold), warm_runs=wr))
        save_json(f'{TAG}-results.json', {**results, 'api_list': api_res})
    results['api_list'] = api_res

    if run_export:
        log('=== B. 1 万行导出实测 ===')
        exp = []
        for name, path, params in [
            ('snapshot_export_typ_gantry_90d', '/base/snapshotflow/listToExport',
             {**snap_base, 'pageSize': 10000, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
            ('fee_export_typ_gantry_90d', '/base/feerecords/listToExport',
             {**fee_base, 'pageSize': 10000, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ]:
            st, body, dt = api_call(path, params)
            rec = {'name': name, 'http': st, 'seconds': round(dt, 3),
                   'bytes': len(body) if isinstance(body, (bytes, str)) else None}
            if isinstance(body, (dict, list)):
                rec['json_rows'] = len(body) if isinstance(body, list) else len(body.get('rows') or [])
            exp.append(rec)
            log(f"  {name}: http={st} {dt:.3f}s")
        results['api_export'] = exp

    if run_backend:
        log('=== C. Backend 9989 JWT 菜单接口实测 ===')
        try:
            bt = backend_login()
            bcases = [
                ('backend_snapshot_list_typ_gantry_90d', '/base/snapshotflow/list',
                 {'pageNum': 1, 'pageSize': 10, 'applyTime1': T0, 'applyTime2': T1,
                  'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
                ('backend_fee_list_typ_gantry_90d', '/base/feerecords/list',
                 {'pageNum': 1, 'pageSize': 10, 'inApplyTime1': T0, 'inApplyTime2': T1,
                  'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
                ('backend_trail_listByCarByTime_90d', '/manager/cartrackinfo/listByCarByTime',
                 {'pageNum': 1, 'pageSize': 10, 'carNo': s['trail_plate'],
                  'applyTime1': T0, 'applyTime2': T1}),
            ]
            bres = []
            for name, path, params in bcases:
                times, sts, totals = [], [], []
                for _ in range(3):
                    st, body, dt = backend_call('GET', path, bt, params)
                    sts.append(st)
                    if isinstance(body, dict):
                        totals.append(body.get('total'))
                    times.append(round(dt, 3))
                bres.append({'name': name, 'endpoint': path, 'http': sts,
                             'times_s': times, 'median_s': round(statistics.median(times), 3),
                             'total': totals[-1] if totals else None})
                log(f"  {name}: http={sts} median={bres[-1]['median_s']}s")
            results['backend_list'] = bres
        except Exception as e:
            log(f"  Backend 实测异常（不影响 API 结果）: {e}")
            results['backend_error'] = str(e)

    log('=== D. 核心 SQL EXPLAIN (ANALYZE, BUFFERS) 去 dim 计划核验 ===')
    explains = []
    explains.append(explain_sql(
        f"""SELECT t.big_id FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode t
            LEFT JOIN jl_data01.ods_szdn_gantry dg ON dg.id = t.gantry_id
            WHERE t.gantry_id = (SELECT id FROM jl_data01.ods_szdn_gantry WHERE gantry_code = '{G_TYP}')
              AND (t.section_id IN (SELECT id FROM jl_data01.ods_szdn_section WHERE section_code = '{SEC_TYP}')
                   OR t.section_id IS NULL)
              AND t.snapshottime >= '{T0}' AND t.snapshottime <= '{T1}'
            ORDER BY t.snapshottime DESC LIMIT 10""", 'snapshot_menu_page_sql'))
    explains.append(explain_sql(
        f"""SELECT t.big_id FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
            WHERE t.gantry_id IN (SELECT g.id FROM jl_data01.ods_szdn_gantry g
                                  JOIN jl_data01.ods_szdn_section s ON s.section_code = g.section_code
                                  WHERE s.section_code = '{SEC_TYP}')
              AND t.gantry_id = (SELECT id FROM jl_data01.ods_szdn_gantry WHERE gantry_code = '{G_TYP}')
              AND t.transtime >= '{T0}' AND t.transtime <= '{T1}'
            ORDER BY t.transtime DESC LIMIT 10""", 'fee_menu_page_sql'))
    explains.append(explain_sql(
        f"""SELECT t.cid::text, t.plate, t.entime, t.extime,
                   jl_data01.opt2_trailpoints_json(t.trailpoints_bin, t.plate) AS trailPoints
            FROM jl_data01.zdata_trail_fitting t
            LEFT JOIN jl_data01.ods_szdn_toll et ON et.id = t.en_station_id
            LEFT JOIN jl_data01.ods_szdn_toll xt ON xt.id = t.ex_station_id
            WHERE t.plate = '{s['trail_plate']}'
              AND t.extime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
              AND t.extime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')
            ORDER BY t.extime DESC LIMIT 10""", 'history_trail_getHistoryTrail_sql'))
    explains.append(explain_sql(
        f"""SELECT t.big_id FROM jl_data01.zdata_trail_fitting t
            WHERE t.plate LIKE '%{PLATE_FRAG}%'
              AND t.extime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
              AND t.extime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')
            ORDER BY t.extime DESC LIMIT 10""", 'fitting_likefrag_90d_sql'))
    results['explain_sql'] = explains

    results['finished_at'] = time.strftime('%F %T')
    results['doc57_50m_baseline'] = DOC57_50M
    save_json(f'{TAG}-results.json', results)
    with open(os.path.join(OUT, f'{TAG}-perf.log'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(LOG_LINES) + '\n')
    log(f'=== 完成，结果写入 {OUT}/{TAG}-results.json ===')


def compare(a_path, b_path, out_md):
    a = json.load(open(a_path, encoding='utf-8'))
    b = json.load(open(b_path, encoding='utf-8')) if b_path and b_path != '-' else {'api_list': []}
    am = {r['name']: r for r in a.get('api_list', [])}
    bm = {r['name']: r for r in b.get('api_list', [])}
    names = list(dict.fromkeys(list(am.keys()) + list(DOC57_50M.keys()) + list(bm.keys())))
    lines = [
        '# 去 dim 直连 ODS 三菜单 50M 查询性能对比', '',
        f'- A 组（当前 opt3 索引）：`{a.get("tag")}` 行数 `{a.get("data_counts")}`',
        f'- B 组（doc 57 覆盖索引+trgm）：`{b.get("tag", "N/A")}`',
        '- 环境差异：本轮沙箱为 4 vCPU cgroup / 8GiB cgroup / PG `shared_buffers=1536MB`；doc 57 基线为 5 vCPU / `shared_buffers=3GB`。', '',
        '| 用例 | A 冷(s) | B 冷(s) | doc57 冷(s) | A 热中位(s) | B 热中位(s) | doc57 热(s) |',
        '|---|---:|---:|---:|---:|---:|---:|',
    ]
    for n in names:
        ra, rb, d = am.get(n, {}), bm.get(n, {}), DOC57_50M.get(n, {})
        ac = (ra.get('cold') or {}).get('seconds')
        bc = (rb.get('cold') or {}).get('seconds')
        lines.append(
            f"| `{n}` | {ac if ac is not None else '—'} | {bc if bc is not None else '—'} | "
            f"{d.get('cold', '—')} | {ra.get('warm_median_seconds', '—')} | "
            f"{rb.get('warm_median_seconds', '—')} | {d.get('warm', '—')} |")
    open(out_md, 'w', encoding='utf-8').write('\n'.join(lines) + '\n')
    print('\n'.join(lines))


if __name__ == '__main__':
    if '--compare' in sys.argv:
        i = sys.argv.index('--compare')
        compare(sys.argv[i + 1], sys.argv[i + 2], sys.argv[i + 3])
    else:
        main()

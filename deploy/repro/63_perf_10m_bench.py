#!/usr/bin/env python3
"""千万级 opt2 数据下三菜单（门架牌识/门架交易/历史轨迹）查询与导出性能实测。

覆盖：
  A. API 内部端点 list（含 join 与 count）：时间 90d / 1d、车牌、门架+路段、组合条件
     每个用例：PG 重启后的冷启动 1 次（可选）+ 热态 3 次，记录 HTTP、total、行数、耗时
  B. API listToExport（legacy 导出路径）：门架+路段 90d、车牌 90d、时间 90d（1 万条上限）
  C. Backend 真实导出（登录 + /base/{snapshotflow,feerecords}/export）：耗时、xlsx 大小、行数、是否 1 万条封顶
  D. Backend 列表与历史轨迹（/manager/cartrackinfo/listByCarByTime）端到端耗时
  E. PG EXPLAIN (ANALYZE, BUFFERS) 等价简化 SQL：记录计划与 buffer 命中/读盘

结果写 perf-results.json，日志写 perf-bench.log（同时输出到 stdout）。
"""
import io
import json
import os
import statistics
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import openpyxl
import psycopg

API = os.environ.get('API_BASE', 'http://127.0.0.1:9902')
BACKEND = os.environ.get('BACKEND_BASE', 'http://127.0.0.1:9989')
TOKEN = os.environ.get('TRAFFIC_INTERNAL_TOKEN', 'cmt-internal-token-2026-opt2')
OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261226-opt2-10m-perf')
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
REDIS = ['docker', 'exec', 'redis-single', 'redis-cli', '-h', '127.0.0.1', '-p', '6379']
T0 = '2025-09-01 00:00:00'
T1 = '2025-11-30 23:59:59'
D0 = '2025-10-01 00:00:00'
D1 = '2025-10-01 23:59:59'
PLATE = '浙A00005'
GANTRY = 'G003536007000110010'
SECTION = '200R500350695000'

LOG_PATH = os.path.join(OUT, 'logs', 'perf-bench.log')
results = {}
log_lines = []


def log(msg):
    line = f"[{time.strftime('%H:%M:%S')}] {msg}"
    print(line, flush=True)
    log_lines.append(line)


def api_call(path, params, raw=False, timeout=300):
    url = API + '/api/v1/internal' + path + '?' + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={'X-Internal-Token': TOKEN})
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read()
            dt = time.time() - t
            if raw:
                return r.status, body, dt
            return r.status, json.loads(body), dt
    except urllib.error.HTTPError as e:
        return e.code, e.read()[:400].decode('utf-8', 'replace'), time.time() - t


def backend_call(method, path, token, params=None, raw=False, timeout=300):
    url = BACKEND + path
    if params:
        url += ('&' if '?' in url else '?') + urllib.parse.urlencode(params)
    headers = {'Authorization': 'Bearer ' + token} if token else {}
    req = urllib.request.Request(url, headers=headers, method=method)
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read()
            dt = time.time() - t
            return r.status, (body if raw else json.loads(body)), dt
    except urllib.error.HTTPError as e:
        return e.code, e.read()[:400].decode('utf-8', 'replace'), time.time() - t


def login():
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
    env = dict(os.environ, PGPASSWORD='pg-test-2026')
    for _ in range(120):
        p = subprocess.run(['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres',
                            '-d', 'traffic', '-tAc', 'select 1'],
                           env=env, capture_output=True, text=True)
        if p.returncode == 0:
            return time.time() - t
        time.sleep(1)
    raise RuntimeError('pg not ready after restart')


def api_case(name, path, params, cold=False, warm_runs=3):
    rec = {'name': name, 'endpoint': path, 'params': params, 'runs': []}
    if cold:
        rt = pg_restart()
        rec['pg_restart_seconds'] = round(rt, 2)
        log(f"  [cold] pg restart {rt:.1f}s")
        attempts = []
        for attempt in range(2):
            st, body, dt = api_call(path, params)
            attempts.append({'http': st, 'seconds': round(dt, 3)})
            if st == 200:
                break
            log(f"  [cold] attempt {attempt+1} failed http={st} body={str(body)[:160]}")
            time.sleep(1)
        rec['cold_attempts'] = attempts
        rec['cold'] = {'http': st, 'seconds': round(dt, 3),
                       'total': body.get('total') if isinstance(body, dict) else None,
                       'rows': len(body.get('rows') or []) if isinstance(body, dict) else None}
        log(f"  [cold] {name}: http={st} {dt:.3f}s total={rec['cold']['total']} rows={rec['cold']['rows']}")
    for i in range(warm_runs):
        st, body, dt = api_call(path, params)
        total = body.get('total') if isinstance(body, dict) else None
        rows = len(body.get('rows') or []) if isinstance(body, dict) else None
        rec['runs'].append({'http': st, 'seconds': round(dt, 3), 'total': total, 'rows': rows})
        log(f"  [warm{i+1}] {name}: http={st} {dt:.3f}s total={total} rows={rows}")
        if st != 200:
            rec['error'] = str(body)[:300]
    if rec['runs']:
        times = [r['seconds'] for r in rec['runs'] if r['http'] == 200]
        if times:
            rec['warm_median_seconds'] = round(statistics.median(times), 3)
            rec['warm_min_seconds'] = round(min(times), 3)
            rec['warm_max_seconds'] = round(max(times), 3)
    return rec


def api_export_case(name, path, params):
    log(f"[API export] {name} params={params}")
    st, body, dt = api_call(path, params)
    rows = body if isinstance(body, list) else []
    rec = {'name': name, 'endpoint': path, 'params': params, 'http': st,
           'seconds': round(dt, 3), 'rows': len(rows),
           'json_bytes': len(json.dumps(rows, ensure_ascii=False).encode('utf-8')) if rows else 0}
    log(f"  {name}: http={st} {dt:.3f}s rows={rec['rows']} bytes={rec['json_bytes']}")
    if st != 200:
        rec['error'] = str(body)[:300]
    return rec


def parse_xlsx(raw):
    wb = openpyxl.load_workbook(io.BytesIO(raw), read_only=True, data_only=True)
    ws = wb.worksheets[0]
    header = None
    data_rows = 0
    first = None
    for idx, row in enumerate(ws.iter_rows(values_only=True)):
        if idx == 0:
            header = [str(c) if c is not None else '' for c in row]
            continue
        if any(c is not None and str(c).strip() != '' for c in row):
            data_rows += 1
            if first is None:
                first = [str(c) if c is not None else '' for c in row[:8]]
    wb.close()
    return {'sheet': ws.title, 'header_cols': len(header or []), 'header_sample': (header or [])[:10],
            'data_rows': data_rows, 'first_row_sample': first}


def backend_export_case(name, path, token, params, filename):
    log(f"[Backend export] {name} params={params}")
    st, raw, dt = backend_call('GET', path, token, params=params, raw=True)
    rec = {'name': name, 'endpoint': path, 'params': params, 'http': st,
           'seconds': round(dt, 3), 'bytes': len(raw) if isinstance(raw, bytes) else 0}
    if st == 200 and isinstance(raw, bytes) and raw[:2] == b'PK':
        os.makedirs(os.path.join(OUT, 'exports'), exist_ok=True)
        fp = os.path.join(OUT, 'exports', filename)
        with open(fp, 'wb') as f:
            f.write(raw)
        rec['file'] = 'exports/' + filename
        try:
            rec['xlsx'] = parse_xlsx(raw)
        except Exception as e:
            rec['xlsx_error'] = str(e)[:200]
    else:
        rec['error'] = (raw[:300].decode('utf-8', 'replace') if isinstance(raw, bytes) else str(raw))[:300]
    log(f"  {name}: http={st} {dt:.3f}s bytes={rec['bytes']} xlsx={rec.get('xlsx')}")
    return rec


def explain_sql(label, sql, cur):
    cur.execute('EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) ' + sql)
    lines = [r[0] for r in cur.fetchall()]
    plan = '\n'.join(lines)
    summary = {}
    for ln in lines:
        s = ln.strip()
        if s.startswith('Planning Time'):
            summary['planning_ms'] = float(s.split(':')[1].strip().split()[0])
        if s.startswith('Execution Time'):
            summary['execution_ms'] = float(s.split(':')[1].strip().split()[0])
    # 关键行：Seq Scan / Index Scan / Bitmap / Buffers
    key = [ln.strip() for ln in lines if any(k in ln for k in (
        'Scan', 'Sort', 'Buffers: shared', 'Heap Fetches', 'Rows Removed'))]
    log(f"[EXPLAIN] {label}: exec={summary.get('execution_ms')}ms")
    for ln in key[:14]:
        log('   ' + ln)
    return {'label': label, 'sql': sql, 'summary': summary, 'plan_text': plan}


def main():
    skip_cold = '--skip-cold' in sys.argv
    skip_export = '--skip-export' in sys.argv
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    os.makedirs(os.path.join(OUT, 'exports'), exist_ok=True)

    conn = psycopg.connect(**PG)
    cur = conn.cursor()

    # 数据规模基线
    counts = {}
    for key, tbl in [('snapshot', 'ods_rt_szdn_snapshot_flow_addcode'),
                     ('fee', 'ods_lwzxsfsj_fee_records_01'),
                     ('fee_ext', 'ods_lwzxsfsj_fee_records_01_ext'),
                     ('trail', 'zdata_trail_fitting')]:
        cur.execute(f'select count(*) from jl_data01.{tbl}')
        counts[key] = cur.fetchone()[0]
    results['data_counts'] = counts
    log(f"data counts: {counts}")

    # ---------- A. API list ----------
    log('=== A. API list 查询实测 ===')
    api_cases = []
    snap_base = {'pageNum': 1, 'pageSize': 10, 'applyTime1': T0, 'applyTime2': T1}
    fee_base = {'pageNum': 1, 'pageSize': 10, 'inApplyTime1': T0, 'inApplyTime2': T1}
    combos = [
        ('snapshot_time_90d', '/base/snapshotflow/list', dict(snap_base), True),
        ('snapshot_time_1d', '/base/snapshotflow/list', {**snap_base, 'applyTime1': D0, 'applyTime2': D1}, False),
        ('snapshot_plate_90d', '/base/snapshotflow/list', {**snap_base, 'platenumber': PLATE}, True),
        ('snapshot_gantry_section_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SECTION, 'code': GANTRY}, True),
        ('snapshot_gantry_section_1d', '/base/snapshotflow/list',
         {**snap_base, 'applyTime1': D0, 'applyTime2': D1, 'sectionCodeStr': SECTION, 'code': GANTRY}, False),
        ('snapshot_gantry_platecolor_cartype_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SECTION, 'code': GANTRY, 'platecolorcode': 2, 'cartypecode': 12}, False),
        ('fee_time_90d', '/base/feerecords/list', dict(fee_base), True),
        ('fee_time_1d', '/base/feerecords/list', {**fee_base, 'inApplyTime1': D0, 'inApplyTime2': D1}, False),
        ('fee_plate_90d', '/base/feerecords/list', {**fee_base, 'vehicleplate': PLATE}, True),
        ('fee_gantry_section_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SECTION, 'code': GANTRY}, True),
        ('fee_gantry_section_1d', '/base/feerecords/list',
         {**fee_base, 'inApplyTime1': D0, 'inApplyTime2': D1, 'sectionCodeStr': SECTION, 'code': GANTRY}, False),
        ('fee_gantry_vehicleclass_type_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SECTION, 'code': GANTRY, 'vehicleclass': '1', 'vehicletype': '1'}, False),
    ]
    for name, path, params, cold in combos:
        log(f"[API list] {name}")
        api_cases.append(api_case(name, path, params, cold=(cold and not skip_cold)))
    results['api_list'] = api_cases

    # ---------- B. API listToExport ----------
    if not skip_export:
        log('=== B. API listToExport 实测 ===')
        api_exports = []
        api_exports.append(api_export_case(
            'snapshot_export_gantry_section_90d', '/base/snapshotflow/listToExport',
            {**snap_base, 'pageSize': 10000, 'sectionCodeStr': SECTION, 'code': GANTRY}))
        api_exports.append(api_export_case(
            'snapshot_export_plate_90d', '/base/snapshotflow/listToExport',
            {**snap_base, 'pageSize': 10000, 'platenumber': PLATE}))
        api_exports.append(api_export_case(
            'snapshot_export_time_90d_cap', '/base/snapshotflow/listToExport',
            {**snap_base, 'pageSize': 10000}))
        api_exports.append(api_export_case(
            'fee_export_gantry_section_90d', '/base/feerecords/listToExport',
            {**fee_base, 'pageSize': 10000, 'sectionCodeStr': SECTION, 'code': GANTRY}))
        api_exports.append(api_export_case(
            'fee_export_plate_90d', '/base/feerecords/listToExport',
            {**fee_base, 'pageSize': 10000, 'vehicleplate': PLATE}))
        api_exports.append(api_export_case(
            'fee_export_time_90d_cap', '/base/feerecords/listToExport',
            {**fee_base, 'pageSize': 10000}))
        results['api_exports'] = api_exports

    # ---------- C. Backend export ----------
    token = login()
    log(f"backend login ok token_len={len(token or '')}")
    if not skip_export:
        log('=== C. Backend export 实测 ===')
        bexports = []
        bexports.append(backend_export_case(
            'backend_snapshot_export_gantry_section_90d', '/base/snapshotflow/export', token,
            {**snap_base, 'pageSize': 10000, 'sectionCodeStr': SECTION, 'code': GANTRY},
            'backend-snapshotflow-gantry-90d.xlsx'))
        bexports.append(backend_export_case(
            'backend_fee_export_gantry_section_90d', '/base/feerecords/export', token,
            {**fee_base, 'pageSize': 10000, 'sectionCodeStr': SECTION, 'code': GANTRY},
            'backend-feerecords-gantry-90d.xlsx'))
        bexports.append(backend_export_case(
            'backend_snapshot_export_time_90d_cap', '/base/snapshotflow/export', token,
            {**snap_base, 'pageSize': 10000},
            'backend-snapshotflow-time-90d-cap.xlsx'))
        bexports.append(backend_export_case(
            'backend_fee_export_time_90d_cap', '/base/feerecords/export', token,
            {**fee_base, 'pageSize': 10000},
            'backend-feerecords-time-90d-cap.xlsx'))
        results['backend_exports'] = bexports

    # ---------- D. Backend 列表 + 历史轨迹 ----------
    log('=== D. Backend 列表与轨迹实测 ===')
    bcases = []
    for name, path, params in [
        ('backend_snapshot_list_plate_90d', '/base/snapshotflow/list',
         {**snap_base, 'platenumber': PLATE}),
        ('backend_snapshot_list_gantry_section_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SECTION, 'code': GANTRY}),
        ('backend_fee_list_plate_90d', '/base/feerecords/list',
         {**fee_base, 'vehicleplate': PLATE}),
        ('backend_fee_list_gantry_section_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SECTION, 'code': GANTRY}),
        ('backend_trail_listByCarByTime_plate_90d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': PLATE, 'plateKey': PLATE, 'applyTime1': T0, 'applyTime2': T1,
          'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_listByCarByTime_plate_2d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': PLATE, 'plateKey': PLATE, 'applyTime1': '2025-11-17 00:00:00',
          'applyTime2': '2025-11-18 23:59:59', 'pageNum': 1, 'pageSize': 10}),
    ]:
        times = []
        last = {}
        for i in range(3):
            st, body, dt = backend_call('GET', path, token, params=params)
            total = body.get('total') if isinstance(body, dict) else None
            rows = len(body.get('rows') or []) if isinstance(body, dict) else None
            times.append(round(dt, 3))
            last = {'http': st, 'total': total, 'rows': rows,
                    'code': body.get('code') if isinstance(body, dict) else None}
            log(f"  {name} run{i+1}: http={st} {dt:.3f}s total={total} rows={rows}")
        bcases.append({'name': name, 'endpoint': path, 'params': params,
                       'runs': times, 'median_seconds': round(statistics.median(times), 3), **last})
    results['backend_lists'] = bcases

    # ---------- E. EXPLAIN ----------
    # 前面的冷启动用例重启过 PG，这里必须重建连接
    try:
        conn.close()
    except Exception:
        pass
    conn = psycopg.connect(**PG)
    cur = conn.cursor()
    with open(os.path.join(OUT, 'perf-results.json'), 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=2)
    log('=== E. PG EXPLAIN (ANALYZE, BUFFERS) ===')
    plans = []
    plans.append(explain_sql(
        'snapshot_time_90d',
        f"""select t.big_id from jl_data01.ods_rt_szdn_snapshot_flow_addcode t
            where t.snapshottime >= '{T0}' and t.snapshottime <= '{T1}'
            order by t.snapshottime desc limit 10""", cur))
    plans.append(explain_sql(
        'snapshot_gantry_section_90d',
        f"""select t.big_id from jl_data01.ods_rt_szdn_snapshot_flow_addcode t
            join jl_data01.dim_gantry dg on dg.gantry_id = t.gantry_id
            join jl_data01.dim_section ds on ds.section_id = coalesce(t.section_id, dg.section_id)
            where t.snapshottime >= '{T0}' and t.snapshottime <= '{T1}'
              and dg.gantry_code = '{GANTRY}' and ds.section_code = '{SECTION}'
            order by t.snapshottime desc limit 10""", cur))
    plans.append(explain_sql(
        'fee_time_90d',
        f"""select t.big_id from jl_data01.ods_lwzxsfsj_fee_records_01 t
            where t.transtime >= '{T0}' and t.transtime <= '{T1}'
            order by t.transtime desc limit 10""", cur))
    plans.append(explain_sql(
        'fee_gantry_section_90d',
        f"""select t.big_id from jl_data01.ods_lwzxsfsj_fee_records_01 t
            join jl_data01.dim_gantry dg on dg.gantry_id = t.gantry_id
            join jl_data01.dim_section ds on ds.section_id = dg.section_id
            where t.transtime >= '{T0}' and t.transtime <= '{T1}'
              and dg.gantry_code = '{GANTRY}' and ds.section_code = '{SECTION}'
            order by t.transtime desc limit 10""", cur))
    results['explain'] = plans

    conn.close()
    with open(os.path.join(OUT, 'perf-results.json'), 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=2)
    with open(LOG_PATH, 'w', encoding='utf-8') as f:
        f.write('\n'.join(log_lines) + '\n')
    log('DONE -> ' + os.path.join(OUT, 'perf-results.json'))
    return 0


if __name__ == '__main__':
    sys.exit(main())

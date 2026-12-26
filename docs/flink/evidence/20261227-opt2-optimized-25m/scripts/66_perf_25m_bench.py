#!/usr/bin/env python3
"""2500 万模拟器真实造数下 snapshot / feerecords / trailfitting 三表查询与导出性能实测。

数据：由 flink-trail-simulator `--mode=bulk --opt2=true` 生成（含 fee_ext 1:1 扩展表）。
覆盖：
  S. 数据规模与质量画像（count、时间范围、ext 1:1 一致性、样本车牌/门架/路段/码值自动发现）
  A. API 内部端点 list（含 join / count / trailpoints 解码），冷启动（重启 PG）+ 热态 3 次
     - snapshot：时间(90d/7d/1d)、车牌精确、门架+路段、热门门架、车牌+门架、颜色+车型组合
     - fee：时间(90d/7d/1d)、车牌精确、门架+路段、热门门架、车型+车种、ext 字段条件
     - trail：`/base/fitting/list`（时间窗、envehicleid LIKE、收费站条件）与
              `/base/sysutil/carTrackQueryByCarNo`（plate 精确 + extime 范围）与 `/base/fitting/{cid}` 详情
  B. API listToExport（snapshot/fee）：典型门架 90d/1d、车牌 90d、热门门架超 1 万截断、宽时间 1 万封顶
  C. Backend 真实导出（登录 + /base/{snapshotflow,feerecords}/export）：耗时、xlsx 大小、行数、封顶
  D. Backend 列表（snapshot/fee）与历史轨迹 `/manager/cartrackinfo/listByCarByTime` 端到端耗时
  E. PG EXPLAIN (ANALYZE, BUFFERS) 代表性 SQL 计划

结果写 OUT/perf-results.json 与 OUT/logs/perf-bench.log。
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
OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261226-opt2-25m-perf')
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
REDIS = ['docker', 'exec', 'redis-single', 'redis-cli', '-h', '127.0.0.1', '-p', '6379']
T0 = '2025-09-01 00:00:00'
T1 = '2025-11-30 23:59:59'
W7_0, W7_1 = '2025-11-24 00:00:00', '2025-11-30 23:59:59'
W30_0, W30_1 = '2025-11-01 00:00:00', '2025-11-30 23:59:59'
D0, D1 = '2025-10-15 00:00:00', '2025-10-15 23:59:59'

LOG_PATH = os.path.join(OUT, 'logs', 'perf-bench.log')
results = {}
log_lines = []


def log(msg):
    line = f"[{time.strftime('%H:%M:%S')}] {msg}"
    print(line, flush=True)
    log_lines.append(line)


def save_results():
    os.makedirs(os.path.dirname(os.path.join(OUT, 'perf-results.json')), exist_ok=True)
    with open(os.path.join(OUT, 'perf-results.json'), 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=2)


def api_call(path, params, raw=False, timeout=600):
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
    except Exception as e:
        return -1, str(e), time.time() - t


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
    except Exception as e:
        return -1, str(e), time.time() - t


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
            time.sleep(1)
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
            if st == 200 and isinstance(body, dict):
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
        if st != 200 or not isinstance(body, dict):
            rec['error'] = str(body)[:300]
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
    if st != 200 or not isinstance(body, list):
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
    key = [ln.strip() for ln in lines if any(k in ln for k in (
        'Scan', 'Sort', 'Buffers: shared', 'Heap Fetches', 'Rows Removed'))]
    log(f"[EXPLAIN] {label}: exec={summary.get('execution_ms')}ms")
    for ln in key[:14]:
        log('   ' + ln)
    return {'label': label, 'sql': sql, 'summary': summary, 'plan_text': plan}


def discover_samples(cur):
    cache_path = os.path.join(OUT, 'discover-cache.json')
    if os.path.exists(cache_path) and '--refresh-samples' not in sys.argv:
        cached = json.load(open(cache_path, encoding='utf-8'))
        results['data_counts'] = cached['counts']
        results['data_time_ranges'] = cached['ranges']
        results['fee_ext_1to1_sample_check'] = cached.get('ext_check')
        results['samples'] = cached['samples']
        log(f"从缓存加载样本与行数画像: {cache_path}")
        return cached['samples']

    log('=== S. 数据画像与样本自动发现 ===')
    counts = {}
    ranges = {}
    for key, tbl, tcol in [('snapshot', 'ods_rt_szdn_snapshot_flow_addcode', 'snapshottime'),
                           ('fee', 'ods_lwzxsfsj_fee_records_01', 'transtime'),
                           ('fee_ext', 'ods_lwzxsfsj_fee_records_01_ext', None),
                           ('trail', 'zdata_trail_fitting', 'extime')]:
        if tcol:
            cur.execute(f'select count(*), min({tcol}), max({tcol}) from jl_data01.{tbl}')
            c, mn, mx = cur.fetchone()
            ranges[key] = [str(mn), str(mx)]
        else:
            cur.execute(f'select count(*) from jl_data01.{tbl}')
            c = cur.fetchone()[0]
        counts[key] = c
        log(f'  {key}: count={c} range={ranges.get(key)}')
        results['data_counts'] = counts
        results['data_time_ranges'] = ranges
        save_results()

    t = time.time()
    cur.execute('''select big_id from jl_data01.ods_lwzxsfsj_fee_records_01
                   where transtime >= '2025-11-15' and transtime < '2025-11-15 00:05:00' limit 20000''')
    sample_ids = [r[0] for r in cur.fetchall()]
    cur.execute('select count(*) from jl_data01.ods_lwzxsfsj_fee_records_01_ext where big_id = any(%s)', (sample_ids,))
    matched_fwd = cur.fetchone()[0]
    results['fee_ext_1to1_sample_check'] = {'sample_size': len(sample_ids), 'fee_to_ext_hit': matched_fwd,
                                           'total_fee': counts['fee'], 'total_fee_ext': counts['fee_ext']}
    log(f"  fee ↔ fee_ext 1:1 抽样校验 sample={len(sample_ids)} hit={matched_fwd}，总行数相等={counts['fee']==counts['fee_ext']}（耗时 {time.time()-t:.2f}s）")

    cur.execute('''
        SELECT s.gantry_id, dg.gantry_code, COALESCE(s.section_id, dg.section_id) AS sid, count(*) c
        FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode s
        JOIN jl_data01.dim_gantry dg ON dg.gantry_id = s.gantry_id
        WHERE s.snapshottime >= '2025-11-15 08:00:00' AND s.snapshottime < '2025-11-15 09:00:00'
        GROUP BY 1,2,3 ORDER BY 4 DESC''')
    ranks = cur.fetchall()
    hot_g = ranks[0]
    typ_g = ranks[min(20, len(ranks) - 1)]
    sids = list({r[2] for r in (hot_g, typ_g)})
    cur.execute('SELECT section_id, section_code, section_name FROM jl_data01.dim_section WHERE section_id = ANY(%s)', (sids,))
    sec_map = {r[0]: (r[1], r[2]) for r in cur.fetchall()}

    def gantry_info(g):
        sid = g[2]
        cur.execute('''SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
                       WHERE gantry_id=%s AND snapshottime>=%s AND snapshottime<=%s''', (g[0], T0, T1))
        c90 = cur.fetchone()[0]
        cur.execute('''SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01
                       WHERE gantry_id=%s AND transtime>=%s AND transtime<=%s''', (g[0], T0, T1))
        f90 = cur.fetchone()[0]
        return {'gantry_id': g[0], 'gantry_code': g[1], 'section_id': sid,
                'section_code': sec_map.get(sid, (None, None))[0],
                'section_name': sec_map.get(sid, (None, None))[1],
                'hour_count': g[3], 'snap_count_90d': c90, 'fee_count_90d': f90}

    hot = gantry_info(hot_g)
    typ = gantry_info(typ_g)
    log(f"  热门门架: {hot}")
    log(f"  典型门架: {typ}")

    cur.execute('''SELECT plate_color, car_type, count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
                   WHERE gantry_id=%s AND snapshottime>=%s AND snapshottime<=%s
                     AND plate_color IS NOT NULL AND car_type IS NOT NULL
                   GROUP BY 1,2 ORDER BY 3 DESC LIMIT 1''', (typ['gantry_id'], T0, T1))
    pc, ct, _ = cur.fetchone()

    cur.execute('''SELECT plate, count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
                   WHERE gantry_id=%s AND snapshottime>=%s AND snapshottime<=%s
                   GROUP BY plate ORDER BY 2 DESC LIMIT 5''', (typ['gantry_id'], T0, T1))
    top_plates = [r[0] for r in cur.fetchall()]
    plate = top_plates[min(2, len(top_plates) - 1)]
    plate2 = top_plates[-1]

    cur.execute('''SELECT plate_color, trade_type, count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01
                   WHERE gantry_id=%s AND transtime>=%s AND transtime<=%s
                     AND plate_color IS NOT NULL AND trade_type IS NOT NULL
                   GROUP BY 1,2 ORDER BY 3 DESC LIMIT 1''', (typ['gantry_id'], T0, T1))
    fpc, ftt, _ = cur.fetchone()

    cur.execute('''SELECT encode(t.cid,'hex'), dt.toll_code FROM jl_data01.zdata_trail_fitting t
                   JOIN jl_data01.dim_toll dt ON dt.toll_id = t.en_station_id
                   WHERE t.plate=%s AND t.extime>=%s AND t.extime<=%s LIMIT 1''', (plate, T0, T1))
    row = cur.fetchone()
    cur.execute('''SELECT plate, count(*) FROM jl_data01.zdata_trail_fitting
                   WHERE extime>='2025-10-15' AND extime<'2025-11-15'
                   GROUP BY plate ORDER BY 2 DESC LIMIT 1''')
    trail_hot_plate, trail_hot_cnt = cur.fetchone()
    if row is None:
        cur.execute('''SELECT encode(t.cid,'hex'), dt.toll_code FROM jl_data01.zdata_trail_fitting t
                       JOIN jl_data01.dim_toll dt ON dt.toll_id = t.en_station_id
                       WHERE t.plate=%s AND t.extime>=%s AND t.extime<=%s LIMIT 1''', (trail_hot_plate, T0, T1))
        row = cur.fetchone()
        plate_trail = trail_hot_plate
    else:
        plate_trail = plate
    cid_hex, toll_code = (row[0], row[1]) if row else (None, None)

    samples = {'trail_plate': plate_trail, 'hot_gantry': hot, 'typical_gantry': typ,
               'snapshot_plate_color': pc, 'snapshot_car_type': ct,
               'plate': plate, 'plate2': plate2, 'plates_at_typical_top5': top_plates,
               'fee_plate_color': str(fpc), 'fee_trade_type': str(ftt),
               'trail_sample_cid': cid_hex, 'trail_entoll_code': toll_code,
               'trail_hot_plate': trail_hot_plate, 'trail_hot_plate_30d_count': trail_hot_cnt}
    results['samples'] = samples
    save_results()
    json.dump({'counts': counts, 'ranges': ranges,
               'ext_check': results['fee_ext_1to1_sample_check'],
               'samples': samples}, open(cache_path, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
    log(f'  samples: {json.dumps(samples, ensure_ascii=False)}')
    return samples


def main():
    skip_cold = '--skip-cold' in sys.argv
    skip_export = '--skip-export' in sys.argv
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    os.makedirs(os.path.join(OUT, 'exports'), exist_ok=True)

    conn = psycopg.connect(**PG)
    cur = conn.cursor()
    cur.execute("SET statement_timeout = 0")
    s = discover_samples(cur)

    G_HOT = s['hot_gantry']['gantry_code']
    SEC_HOT = s['hot_gantry']['section_code']
    G_TYP = s['typical_gantry']['gantry_code']
    SEC_TYP = s['typical_gantry']['section_code']
    PLATE = s['plate']
    PLATE2 = s['plate2']
    PC = s['snapshot_plate_color']
    CT = s['snapshot_car_type']
    VPC = s['fee_plate_color']
    VTT = s['fee_trade_type']

    # ---------- A. API list ----------
    log('=== A. API list 查询实测 ===')
    api_cases = []
    snap_base = {'pageNum': 1, 'pageSize': 10, 'applyTime1': T0, 'applyTime2': T1}
    fee_base = {'pageNum': 1, 'pageSize': 10, 'inApplyTime1': T0, 'inApplyTime2': T1}
    snap_w7 = {**snap_base, 'applyTime1': W7_0, 'applyTime2': W7_1}
    fee_w7 = {**fee_base, 'inApplyTime1': W7_0, 'inApplyTime2': W7_1}
    combos = [
        ('snapshot_time_90d', '/base/snapshotflow/list', dict(snap_base), True, 3),
        ('snapshot_time_30d', '/base/snapshotflow/list',
         {**snap_base, 'applyTime1': W30_0, 'applyTime2': W30_1}, False, 3),
        ('snapshot_time_7d', '/base/snapshotflow/list', dict(snap_w7), False, 3),
        ('snapshot_time_1d', '/base/snapshotflow/list', {**snap_base, 'applyTime1': D0, 'applyTime2': D1}, False, 3),
        ('snapshot_plate_90d', '/base/snapshotflow/list', {**snap_base, 'platenumber': PLATE}, True, 3),
        ('snapshot_plate_1d', '/base/snapshotflow/list',
         {**snap_base, 'applyTime1': D0, 'applyTime2': D1, 'platenumber': PLATE}, False, 3),
        ('snapshot_plate2_90d', '/base/snapshotflow/list', {**snap_base, 'platenumber': PLATE2}, False, 3),
        ('snapshot_typ_gantry_section_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, True, 3),
        ('snapshot_typ_gantry_section_1d', '/base/snapshotflow/list',
         {**snap_base, 'applyTime1': D0, 'applyTime2': D1, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, False, 3),
        ('snapshot_hot_gantry_90d', '/base/snapshotflow/list',
         {**snap_base, 'code': G_HOT}, False, 3),
        ('snapshot_gantry_plate_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP, 'platenumber': PLATE}, False, 3),
        ('snapshot_gantry_platecolor_cartype_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP,
          'platecolorcode': PC, 'cartypecode': CT}, False, 3),
        ('fee_time_90d', '/base/feerecords/list', dict(fee_base), True, 3),
        ('fee_time_7d', '/base/feerecords/list', dict(fee_w7), False, 3),
        ('fee_time_1d', '/base/feerecords/list', {**fee_base, 'inApplyTime1': D0, 'inApplyTime2': D1}, False, 3),
        ('fee_plate_90d', '/base/feerecords/list', {**fee_base, 'vehicleplate': PLATE}, True, 3),
        ('fee_plate_1d', '/base/feerecords/list',
         {**fee_base, 'inApplyTime1': D0, 'inApplyTime2': D1, 'vehicleplate': PLATE}, False, 3),
        ('fee_typ_gantry_section_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, True, 3),
        ('fee_typ_gantry_section_1d', '/base/feerecords/list',
         {**fee_base, 'inApplyTime1': D0, 'inApplyTime2': D1, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, False, 3),
        ('fee_hot_gantry_90d', '/base/feerecords/list', {**fee_base, 'code': G_HOT}, False, 3),
        ('fee_gantry_plate_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP, 'vehicleplate': PLATE}, False, 3),
        ('fee_gantry_platecolor_tradetype_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP, 'plateColor': VPC, 'tradetype': VTT}, False, 3),
        # ---- trailfitting（25M）----
        ('fitting_time_1d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'startTime': D0, 'endTime': D1}, False, 3),
        ('fitting_time_7d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'startTime': W7_0, 'endTime': W7_1}, True, 3),
        ('fitting_envehicleid_like_90d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'envehicleid': s['trail_plate'], 'startTime': T0, 'endTime': T1}, True, 2),
        ('fitting_envehicleid_like_7d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'envehicleid': s['trail_plate'], 'startTime': W7_0, 'endTime': W7_1}, False, 3),
        ('fitting_entoll_time_7d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'entollstationid': s['trail_entoll_code'],
          'startTime': W7_0, 'endTime': W7_1}, False, 3),
        ('trackByCarNo_plate_1d', '/base/sysutil/carTrackQueryByCarNo',
         {'pageNum': 1, 'pageSize': 10, 'carNo': s['trail_plate'], 'applyTime1': D0, 'applyTime2': D1}, False, 3),
        ('trackByCarNo_plate_7d', '/base/sysutil/carTrackQueryByCarNo',
         {'pageNum': 1, 'pageSize': 10, 'carNo': s['trail_plate'], 'applyTime1': W7_0, 'applyTime2': W7_1}, False, 3),
        ('trackByCarNo_plate_90d', '/base/sysutil/carTrackQueryByCarNo',
         {'pageNum': 1, 'pageSize': 10, 'carNo': s['trail_plate'], 'applyTime1': T0, 'applyTime2': T1}, True, 3),
        ('trackByCarNo_hot_plate_90d', '/base/sysutil/carTrackQueryByCarNo',
         {'pageNum': 1, 'pageSize': 10, 'carNo': s['trail_hot_plate'], 'applyTime1': T0, 'applyTime2': T1}, False, 3),
    ]
    for name, path, params, cold, wr in combos:
        log(f"[API list] {name}")
        api_cases.append(api_case(name, path, params, cold=(cold and not skip_cold), warm_runs=wr))
    results['api_list'] = api_cases
    save_results()

    if s['trail_sample_cid']:
        api_cases.append(api_case(
            'fitting_detail_by_cid', '/base/fitting/' + s['trail_sample_cid'], {}, warm_runs=3))
        results['api_list'] = api_cases
        save_results()

    # ---------- B. API listToExport ----------
    if not skip_export:
        log('=== B. API listToExport 实测 ===')
        # listToExport 内部调用 startPage()，分页参数 pageSize 即导出条数上限（LEGACY_EXPORT_LIMIT 封顶）
        snap_base = {**snap_base, 'pageSize': 10000}
        fee_base = {**fee_base, 'pageSize': 10000}
        api_exports = []
        api_exports.append(api_export_case(
            'snapshot_export_typ_gantry_90d', '/base/snapshotflow/listToExport',
            {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}))
        api_exports.append(api_export_case(
            'snapshot_export_typ_gantry_1d', '/base/snapshotflow/listToExport',
            {**snap_base, 'applyTime1': D0, 'applyTime2': D1, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}))
        api_exports.append(api_export_case(
            'snapshot_export_plate_90d', '/base/snapshotflow/listToExport',
            {**snap_base, 'platenumber': PLATE}))
        api_exports.append(api_export_case(
            'snapshot_export_hot_gantry_90d_cap', '/base/snapshotflow/listToExport',
            {**snap_base, 'code': G_HOT}))
        api_exports.append(api_export_case(
            'snapshot_export_time_90d_cap', '/base/snapshotflow/listToExport',
            dict(snap_base)))
        api_exports.append(api_export_case(
            'snapshot_export_time_90d_req50k_cap', '/base/snapshotflow/listToExport',
            {**snap_base, 'pageSize': 50000}))
        api_exports.append(api_export_case(
            'fee_export_typ_gantry_90d', '/base/feerecords/listToExport',
            {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}))
        api_exports.append(api_export_case(
            'fee_export_typ_gantry_1d', '/base/feerecords/listToExport',
            {**fee_base, 'inApplyTime1': D0, 'inApplyTime2': D1, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}))
        api_exports.append(api_export_case(
            'fee_export_plate_90d', '/base/feerecords/listToExport',
            {**fee_base, 'vehicleplate': PLATE}))
        api_exports.append(api_export_case(
            'fee_export_hot_gantry_90d_cap', '/base/feerecords/listToExport',
            {**fee_base, 'code': G_HOT}))
        api_exports.append(api_export_case(
            'fee_export_time_90d_cap', '/base/feerecords/listToExport',
            dict(fee_base)))
        results['api_exports'] = api_exports
        save_results()

    # ---------- C/D. Backend 导出与列表 ----------
    token = login()
    log(f"backend login ok token_len={len(token or '')}")
    if not skip_export:
        log('=== C. Backend export 实测 ===')
        bexports = []
        bexports.append(backend_export_case(
            'backend_snapshot_export_typ_gantry_90d', '/base/snapshotflow/export', token,
            {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP},
            'backend-snapshotflow-typ-gantry-90d.xlsx'))
        bexports.append(backend_export_case(
            'backend_snapshot_export_typ_gantry_1d', '/base/snapshotflow/export', token,
            {**snap_base, 'applyTime1': D0, 'applyTime2': D1, 'sectionCodeStr': SEC_TYP, 'code': G_TYP},
            'backend-snapshotflow-typ-gantry-1d.xlsx'))
        bexports.append(backend_export_case(
            'backend_snapshot_export_hot_gantry_90d_cap', '/base/snapshotflow/export', token,
            {**snap_base, 'code': G_HOT},
            'backend-snapshotflow-hot-gantry-90d-cap.xlsx'))
        bexports.append(backend_export_case(
            'backend_snapshot_export_time_90d_cap', '/base/snapshotflow/export', token,
            dict(snap_base),
            'backend-snapshotflow-time-90d-cap.xlsx'))
        bexports.append(backend_export_case(
            'backend_fee_export_typ_gantry_90d', '/base/feerecords/export', token,
            {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP},
            'backend-feerecords-typ-gantry-90d.xlsx'))
        bexports.append(backend_export_case(
            'backend_fee_export_typ_gantry_1d', '/base/feerecords/export', token,
            {**fee_base, 'inApplyTime1': D0, 'inApplyTime2': D1, 'sectionCodeStr': SEC_TYP, 'code': G_TYP},
            'backend-feerecords-typ-gantry-1d.xlsx'))
        bexports.append(backend_export_case(
            'backend_fee_export_hot_gantry_90d_cap', '/base/feerecords/export', token,
            {**fee_base, 'code': G_HOT},
            'backend-feerecords-hot-gantry-90d-cap.xlsx'))
        bexports.append(backend_export_case(
            'backend_fee_export_time_90d_cap', '/base/feerecords/export', token,
            dict(fee_base),
            'backend-feerecords-time-90d-cap.xlsx'))
        results['backend_exports'] = bexports
        save_results()

    log('=== D. Backend 列表与历史轨迹端到端实测 ===')
    bcases = []
    for name, path, params in [
        ('backend_snapshot_list_plate_90d', '/base/snapshotflow/list',
         {**snap_base, 'platenumber': PLATE}),
        ('backend_snapshot_list_typ_gantry_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('backend_snapshot_list_time_7d', '/base/snapshotflow/list', dict(snap_w7)),
        ('backend_fee_list_plate_90d', '/base/feerecords/list',
         {**fee_base, 'vehicleplate': PLATE}),
        ('backend_fee_list_typ_gantry_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('backend_fee_list_time_7d', '/base/feerecords/list', dict(fee_w7)),
        ('backend_trail_plate_1d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_plate'], 'plateKey': s['trail_plate'], 'applyTime1': D0, 'applyTime2': D1,
          'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_7d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_plate'], 'plateKey': s['trail_plate'], 'applyTime1': W7_0, 'applyTime2': W7_1,
          'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_90d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_plate'], 'plateKey': s['trail_plate'], 'applyTime1': T0, 'applyTime2': T1,
          'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_no_time', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_plate'], 'plateKey': s['trail_plate'], 'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_hot_plate_90d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_hot_plate'], 'plateKey': s['trail_hot_plate'],
          'applyTime1': T0, 'applyTime2': T1, 'pageNum': 1, 'pageSize': 10}),
    ]:
        times = []
        last = {}
        for i in range(3):
            st, body, dt = backend_call('GET', path, token, params=params)
            total = body.get('total') if isinstance(body, dict) else None
            rows = len(body.get('rows') or []) if isinstance(body, dict) else None
            code = body.get('code') if isinstance(body, dict) else None
            times.append(round(dt, 3))
            last = {'http': st, 'total': total, 'rows': rows, 'code': code}
            log(f"  {name} run{i+1}: http={st} code={code} {dt:.3f}s total={total} rows={rows}")
            if st != 200 or (isinstance(body, dict) and code != 200):
                last['error'] = str(body)[:250]
                log(f"     body={str(body)[:250]}")
                break
        bcases.append({'name': name, 'endpoint': path, 'params': params,
                       'runs': times,
                       'median_seconds': round(statistics.median(times), 3) if times else None, **last})
    results['backend_lists'] = bcases
    save_results()

    # ---------- E. EXPLAIN ----------
    log('=== E. PG EXPLAIN (ANALYZE, BUFFERS) ===')
    try:
        conn.close()
    except Exception:
        pass
    conn = psycopg.connect(**PG)
    conn.autocommit = True
    cur = conn.cursor()
    cur.execute("SET statement_timeout = '180s'")
    plans = []
    explain_list = [
        ('snapshot_typ_gantry_time_limit10',
         f"""select t.big_id from jl_data01.ods_rt_szdn_snapshot_flow_addcode t
             join jl_data01.dim_gantry dg on dg.gantry_id = t.gantry_id
             where t.snapshottime >= '{T0}' and t.snapshottime <= '{T1}' and dg.gantry_code = '{G_TYP}'
             order by t.snapshottime desc limit 10"""),
        ('snapshot_plate_time_limit10',
         f"""select t.big_id from jl_data01.ods_rt_szdn_snapshot_flow_addcode t
             where t.plate = '{PLATE}' and t.snapshottime >= '{T0}' and t.snapshottime <= '{T1}'
             order by t.snapshottime desc limit 10"""),
        ('snapshot_time_7d_limit10',
         f"""select t.big_id from jl_data01.ods_rt_szdn_snapshot_flow_addcode t
             where t.snapshottime >= '{W7_0}' and t.snapshottime <= '{W7_1}'
             order by t.snapshottime desc limit 10"""),
        ('fee_typ_gantry_time_limit10',
         f"""select t.big_id from jl_data01.ods_lwzxsfsj_fee_records_01 t
             join jl_data01.dim_gantry dg on dg.gantry_id = t.gantry_id
             where t.transtime >= '{T0}' and t.transtime <= '{T1}' and dg.gantry_code = '{G_TYP}'
             order by t.transtime desc limit 10"""),
        ('fee_plate_ext_join_limit10',
         f"""select t.big_id, e.algorithm_identifier from jl_data01.ods_lwzxsfsj_fee_records_01 t
             left join jl_data01.ods_lwzxsfsj_fee_records_01_ext e on e.big_id = t.big_id
             where t.plate = '{PLATE}' and t.transtime >= '{T0}' and t.transtime <= '{T1}'
             order by t.transtime desc limit 10"""),
        ('trail_plate_time_limit10',
         f"""select t.big_id from jl_data01.zdata_trail_fitting t
             where t.plate = '{s['trail_plate']}' and t.extime >= '{T0}' and t.extime <= '{T1}'
             order by t.extime limit 10"""),
        ('trail_time_1d_limit10',
         f"""select t.big_id from jl_data01.zdata_trail_fitting t
             where t.extime >= '{D0}' and t.extime <= '{D1}'
             order by t.extime limit 10"""),
    ]
    for label, sql in explain_list:
        try:
            plans.append(explain_sql(label, sql, cur))
        except Exception as e:
            log(f"[EXPLAIN ERR] {label}: {e}")
            plans.append({'label': label, 'sql': sql, 'error': str(e)})
    results['explain'] = plans

    conn.close()
    save_results()
    with open(LOG_PATH, 'w', encoding='utf-8') as f:
        f.write('\n'.join(log_lines) + '\n')
    log('DONE -> ' + os.path.join(OUT, 'perf-results.json'))
    return 0


if __name__ == '__main__':
    sys.exit(main())

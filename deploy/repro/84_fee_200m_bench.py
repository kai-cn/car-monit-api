#!/usr/bin/env python3
"""opt2 feerecords（2 亿行 + fee_ext 1:1）多条件查询与导出性能实测。

数据：flink-trail-simulator --mode=bulk --opt2=true --tables=fee，fee/fee_ext 各 200,000,000 行。
覆盖：
  S. 数据画像与样本发现（行数、时间范围、fee_ext 1:1、热门/典型门架、路段、车牌、颜色/交易类型/车型车种）
  A. API 内部 list：时间(90d/7d/1d)、车牌、门架+路段、热门门架、多条件（门架+颜色+交易类型、门架+车型+车种）、深分页
  B. API listToExport：1 万行（门架+路段 90d/1d、热门门架、时间 90d、车牌、50k 大导出）
  C. Backend 列表（pageSize=10）与导出（/base/feerecords/export，1 万行 xlsx）
  D. SQL 层 EXPLAIN (ANALYZE, BUFFERS)：列表/导出/count 计划
用法：
  OUT_DIR=<证据目录> python3 deploy/repro/84_fee_200m_bench.py [--skip-cold] [--skip-export] [--refresh-samples]
结果写 OUT/perf-fee-200m.json 与 OUT/logs/perf-fee-200m.log。
"""
import json
import os
import statistics
import sys
import time
from importlib.util import spec_from_file_location, module_from_spec

import psycopg

HERE = os.path.dirname(os.path.abspath(__file__))
spec = spec_from_file_location('bench66', os.path.join(HERE, '66_perf_25m_bench.py'))
m = module_from_spec(spec)
spec.loader.exec_module(m)

OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261227-opt2-200m-perf/run')
os.environ['OUT_DIR'] = OUT
m.OUT = OUT
T0, T1 = m.T0, m.T1
W7_0, W7_1 = m.W7_0, m.W7_1
D0, D1 = m.D0, m.D1
PG = m.PG
LOG = []


def log(msg):
    line = f"[{time.strftime('%H:%M:%S')}] {msg}"
    print(line, flush=True)
    LOG.append(line)


def save(res):
    os.makedirs(OUT, exist_ok=True)
    path = os.path.join(OUT, 'perf-fee-200m.json')
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(res, f, ensure_ascii=False, indent=2)
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    with open(os.path.join(OUT, 'logs', 'perf-fee-200m.log'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(LOG) + '\n')


def discover_samples(cur):
    cache_path = os.path.join(OUT, 'discover-cache.json')
    if os.path.exists(cache_path) and '--refresh-samples' not in sys.argv:
        cached = json.load(open(cache_path, encoding='utf-8'))
        log(f"从缓存加载样本: {cache_path}")
        return cached

    log('=== S. 数据画像与样本自动发现 ===')
    counts, ranges = {}, {}
    for key, tbl, tcol in [('fee', 'ods_lwzxsfsj_fee_records_01', 'transtime'),
                           ('fee_ext', 'ods_lwzxsfsj_fee_records_01_ext', None)]:
        if tcol:
            cur.execute(f'select count(*), min({tcol}), max({tcol}) from jl_data01.{tbl}')
            c, mn, mx = cur.fetchone()
            ranges[key] = [str(mn), str(mx)]
        else:
            cur.execute(f'select count(*) from jl_data01.{tbl}')
            c = cur.fetchone()[0]
        counts[key] = c
        log(f'  {key}: count={c} range={ranges.get(key)}')

    t = time.time()
    cur.execute('''select big_id from jl_data01.ods_lwzxsfsj_fee_records_01
                   where transtime >= '2025-11-15' and transtime < '2025-11-15 00:05:00' limit 20000''')
    sample_ids = [r[0] for r in cur.fetchall()]
    cur.execute('select count(*) from jl_data01.ods_lwzxsfsj_fee_records_01_ext where big_id = any(%s)', (sample_ids,))
    matched = cur.fetchone()[0]
    ext_check = {'sample_size': len(sample_ids), 'fee_to_ext_hit': matched,
                 'total_fee': counts['fee'], 'total_fee_ext': counts['fee_ext']}
    log(f"  fee ↔ fee_ext 1:1 抽样 sample={len(sample_ids)} hit={matched} 总行数相等={counts['fee']==counts['fee_ext']} ({time.time()-t:.1f}s)")

    cur.execute('''
        SELECT t.gantry_id, dg.gantry_code, dg.section_id, count(*) c
        FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
        JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
        WHERE t.transtime >= '2025-11-15 08:00:00' AND t.transtime < '2025-11-15 09:00:00'
        GROUP BY 1,2,3 ORDER BY 4 DESC''')
    ranks = cur.fetchall()
    hot_g = ranks[0]
    typ_g = ranks[min(20, len(ranks) - 1)]
    sids = list({r[2] for r in (hot_g, typ_g)})
    cur.execute('SELECT section_id, section_code, section_name FROM jl_data01.dim_section WHERE section_id = ANY(%s)', (sids,))
    sec_map = {r[0]: (r[1], r[2]) for r in cur.fetchall()}

    def gantry_info(g):
        sid = g[2]
        cur.execute('''SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01
                       WHERE gantry_id=%s AND transtime>=%s AND transtime<=%s''', (g[0], T0, T1))
        f90 = cur.fetchone()[0]
        return {'gantry_id': g[0], 'gantry_code': g[1], 'section_id': sid,
                'section_code': sec_map.get(sid, (None, None))[0],
                'section_name': sec_map.get(sid, (None, None))[1],
                'hour_count': g[3], 'fee_count_90d': f90}

    hot, typ = gantry_info(hot_g), gantry_info(typ_g)
    log(f"  热门门架: {hot}")
    log(f"  典型门架: {typ}")

    cur.execute('''SELECT plate_color::text, trade_type::text, count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01
                   WHERE gantry_id=%s AND transtime>=%s AND transtime<=%s
                     AND plate_color IS NOT NULL AND trade_type IS NOT NULL
                   GROUP BY 1,2 ORDER BY 3 DESC LIMIT 1''', (typ['gantry_id'], T0, T1))
    vpc, vtt, _ = cur.fetchone()

    cur.execute('''SELECT vehicle_class::text, vehicle_type::text, count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01
                   WHERE gantry_id=%s AND transtime>=%s AND transtime<=%s
                     AND vehicle_class IS NOT NULL AND vehicle_type IS NOT NULL
                   GROUP BY 1,2 ORDER BY 3 DESC LIMIT 1''', (typ['gantry_id'], T0, T1))
    vcl, vty, _ = cur.fetchone()

    cur.execute('''SELECT plate, count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01
                   WHERE gantry_id=%s AND transtime>=%s AND transtime<=%s
                   GROUP BY plate ORDER BY 2 DESC LIMIT 5''', (typ['gantry_id'], T0, T1))
    top_plates = [r[0] for r in cur.fetchall()]
    plate = top_plates[min(2, len(top_plates) - 1)]

    samples = {'hot_gantry': hot, 'typical_gantry': typ, 'plate': plate,
               'plate_color': vpc, 'trade_type': vtt,
               'vehicle_class': vcl, 'vehicle_type': vty,
               'top_plates': top_plates}
    cached = {'counts': counts, 'ranges': ranges, 'ext_check': ext_check, 'samples': samples}
    with open(cache_path, 'w', encoding='utf-8') as f:
        json.dump(cached, f, ensure_ascii=False, indent=2)
    return cached


def warm_case(name, path, params, runs=3, timeout=180):
    times, last = [], {}
    for i in range(runs):
        st, body, dt = m.api_call(path, params, timeout=timeout)
        total = body.get('total') if isinstance(body, dict) else None
        rows = len(body.get('rows') or []) if isinstance(body, dict) else None
        code = body.get('code') if isinstance(body, dict) else None
        times.append(round(dt, 3))
        last = {'http': st, 'code': code, 'total': total, 'rows': rows}
        log(f'  [list] {name} run{i+1}: http={st} code={code} {dt:.3f}s total={total} rows={rows}')
        if st != 200:
            last['error'] = str(body)[:240]
            break
    rec = {'name': name, 'endpoint': path, 'params': params, 'runs': times,
           'median_seconds': round(statistics.median(times), 3) if times else None, **last}
    return rec


def sql_explain(conn, label, sql, runs=2, timeout='180s'):
    conn.autocommit = True
    cur = conn.cursor()
    cur.execute(f"SET statement_timeout = '{timeout}'")
    out = {'label': label, 'runs': [], 'sql': sql}
    for i in range(runs):
        t = time.time()
        try:
            cur.execute('EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) ' + sql)
            lines = [r[0] for r in cur.fetchall()]
        except Exception as e:
            out['error'] = str(e)[:300]
            out['runs'].append(round(time.time() - t, 3))
            log(f'  [sql] {label}: ERROR {str(e)[:160]}')
            break
        wall = time.time() - t
        text = '\n'.join(lines)
        ms = None
        for ln in lines:
            if ln.strip().startswith('Execution Time'):
                ms = float(ln.split(':')[1].strip().split()[0])
        out['runs'].append(round((ms / 1000.0) if ms is not None else wall, 3))
        if i == 0:
            out['plan_text'] = text
            out['has_subplan'] = 'SubPlan' in text
            out['has_fee_ext_node'] = 'fee_records_01_ext' in text
            out['has_index_only'] = 'Index Only Scan' in text
    if out['runs']:
        out['median_seconds'] = round(statistics.median(out['runs']), 3)
    log(f'  [sql] {label}: runs={out["runs"]} median={out.get("median_seconds")}s '
        f'idxonly={out.get("has_index_only")} fee_ext={out.get("has_fee_ext_node")}')
    return out


def main():
    skip_cold = '--skip-cold' in sys.argv
    skip_export = '--skip-export' in sys.argv
    tag = os.environ.get('TAG', 'baseline')
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    os.makedirs(os.path.join(OUT, 'exports'), exist_ok=True)

    conn = psycopg.connect(**PG)
    conn.autocommit = True
    cur = conn.cursor()
    cached = discover_samples(cur)
    s = cached['samples']
    G_TYP, SEC_TYP = s['typical_gantry']['gantry_code'], s['typical_gantry']['section_code']
    G_HOT = s['hot_gantry']['gantry_code']
    PLATE = s['plate']
    VPC, VTT = s['plate_color'], s['trade_type']
    VCL, VTY = s['vehicle_class'], s['vehicle_type']
    log(f'=== TAG={tag} OUT={OUT} gantry={G_TYP} section={SEC_TYP} hot={G_HOT} plate={PLATE} '
        f'color={VPC} trade={VTT} vclass={VCL} vtype={VTY} ===')

    res = {'tag': tag, 'time': time.strftime('%Y-%m-%d %H:%M:%S'),
           'data_counts': cached['counts'], 'data_time_ranges': cached['ranges'],
           'fee_ext_1to1_sample_check': cached['ext_check'],
           'samples': s}

    fee_base = {'pageNum': 1, 'pageSize': 10, 'inApplyTime1': T0, 'inApplyTime2': T1}
    fee_w7 = {**fee_base, 'inApplyTime1': W7_0, 'inApplyTime2': W7_1}
    fee_1d = {**fee_base, 'inApplyTime1': D0, 'inApplyTime2': D1}

    # ---------- A. API 列表 ----------
    log('=== A. API list ===')
    lists = []
    cases = [
        ('fee_time_90d', '/base/feerecords/list', dict(fee_base), True),
        ('fee_time_7d', '/base/feerecords/list', dict(fee_w7), True),
        ('fee_time_1d', '/base/feerecords/list', dict(fee_1d), False),
        ('fee_plate_90d', '/base/feerecords/list', {**fee_base, 'vehicleplate': PLATE}, True),
        ('fee_plate_1d', '/base/feerecords/list', {**fee_1d, 'vehicleplate': PLATE}, False),
        ('fee_typ_gantry_section_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, True),
        ('fee_typ_gantry_section_1d', '/base/feerecords/list',
         {**fee_1d, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, False),
        ('fee_hot_gantry_90d', '/base/feerecords/list', {**fee_base, 'code': G_HOT}, False),
        ('fee_gantry_plate_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP, 'vehicleplate': PLATE}, False),
        ('fee_gantry_platecolor_tradetype_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP,
          'plateColor': VPC, 'tradetype': VTT}, True),
        ('fee_gantry_vehicleclass_vehicletype_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP,
          'vehicleclass': VCL, 'vehicletype': VTY}, False),
        ('fee_time_90d_page100', '/base/feerecords/list',
         {**fee_base, 'pageNum': 100, 'pageSize': 10}, False),
    ]
    for name, path, params, cold in cases:
        if cold and not skip_cold:
            log(f'[API list][cold] {name}')
            rec = m.api_case(name, path, params, cold=True, warm_runs=3)
            rec['endpoint'] = path
            lists.append(rec)
        else:
            lists.append(warm_case(name, path, params, runs=3))
    res['api_list'] = lists
    save(res)

    # ---------- B. API 导出 ----------
    if not skip_export:
        log('=== B. API listToExport ===')
        fee_exp = {**fee_base, 'pageSize': 10000}
        exports = []
        for name, params in [
            ('fee_export_typ_gantry_90d',
             {**fee_exp, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
            ('fee_export_typ_gantry_1d',
             {**fee_exp, 'inApplyTime1': D0, 'inApplyTime2': D1,
              'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
            ('fee_export_plate_90d', {**fee_exp, 'vehicleplate': PLATE}),
            ('fee_export_hot_gantry_90d_cap', {**fee_exp, 'code': G_HOT}),
            ('fee_export_time_90d_cap', dict(fee_exp)),
            ('fee_export_time_90d_req50k_cap', {**fee_exp, 'pageSize': 50000}),
        ]:
            exports.append(m.api_export_case(name, '/base/feerecords/listToExport', params))
        res['api_exports'] = exports
        save(res)

    # ---------- C. Backend 列表与导出 ----------
    token = m.login()
    log(f'backend login ok token_len={len(token or "")}')
    blog = []
    for name, path, params in [
        ('backend_fee_list_plate_90d', '/base/feerecords/list', {**fee_base, 'vehicleplate': PLATE}),
        ('backend_fee_list_typ_gantry_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('backend_fee_list_time_7d', '/base/feerecords/list', dict(fee_w7)),
        ('backend_fee_list_gantry_platecolor_tradetype_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP,
          'plateColor': VPC, 'tradetype': VTT}),
    ]:
        times, last = [], {}
        for i in range(3):
            st, body, dt = m.backend_call('GET', path, token, params=params)
            code = body.get('code') if isinstance(body, dict) else None
            total = body.get('total') if isinstance(body, dict) else None
            rows = len(body.get('rows') or []) if isinstance(body, dict) else None
            times.append(round(dt, 3))
            last = {'http': st, 'code': code, 'total': total, 'rows': rows}
            log(f'  [be list] {name} run{i+1}: http={st} code={code} {dt:.3f}s total={total} rows={rows}')
            if st != 200 or code != 200:
                last['error'] = str(body)[:240]
                break
        blog.append({'name': name, 'endpoint': path, 'params': params, 'runs': times,
                     'median_seconds': round(statistics.median(times), 3) if times else None, **last})
    res['backend_lists'] = blog
    save(res)

    if not skip_export:
        log('=== C2. Backend export ===')
        fee_exp = {**fee_base, 'pageSize': 10000}
        bexp = []
        for name, params, fn in [
            ('backend_fee_export_typ_gantry_90d',
             {**fee_exp, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, f'fee-typ-{tag}.xlsx'),
            ('backend_fee_export_typ_gantry_1d',
             {**fee_exp, 'inApplyTime1': D0, 'inApplyTime2': D1,
              'sectionCodeStr': SEC_TYP, 'code': G_TYP}, f'fee-typ-1d-{tag}.xlsx'),
            ('backend_fee_export_hot_gantry_90d_cap',
             {**fee_exp, 'code': G_HOT}, f'fee-hot-{tag}.xlsx'),
            ('backend_fee_export_time_90d_cap', dict(fee_exp), f'fee-time-{tag}.xlsx'),
            ('backend_fee_export_plate_90d',
             {**fee_exp, 'vehicleplate': PLATE}, f'fee-plate-{tag}.xlsx'),
        ]:
            bexp.append(m.backend_export_case(name, '/base/feerecords/export', token, params, fn))
        res['backend_exports'] = bexp
        save(res)

    # ---------- D. SQL EXPLAIN ----------
    log('=== D. SQL EXPLAIN (ANALYZE, BUFFERS) ===')
    try:
        conn.close()
    except Exception:
        pass
    conn = psycopg.connect(**PG)
    conn.autocommit = True
    sqlres = []
    fee_where_typ = f"""WHERE t.gantry_id = (SELECT gantry_id FROM jl_data01.dim_gantry WHERE gantry_code='{G_TYP}')
 AND t.transtime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
 AND t.transtime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')"""
    fee_where_plate = f"""WHERE t.plate='{PLATE}'
 AND t.transtime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
 AND t.transtime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')"""
    fee_where_time = f"""WHERE t.transtime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
 AND t.transtime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')"""
    fee_where_multi = fee_where_typ + f"\n AND t.plate_color={VPC}::smallint AND t.trade_type={VTT}::smallint"
    sqlres.append(sql_explain(conn, 'fee_time_90d_count', f'SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 t {fee_where_time}', runs=2, timeout='120s'))
    sqlres.append(sql_explain(conn, 'fee_time_7d_count', f"""SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
 WHERE t.transtime >= to_timestamp('{W7_0}','yyyy-mm-dd HH24:MI:SS') AND t.transtime <= to_timestamp('{W7_1}','yyyy-mm-dd HH24:MI:SS')""", runs=2))
    sqlres.append(sql_explain(conn, 'fee_typ_gantry_section_90d_list10',
                              f"""SELECT t.big_id, t.transtime, t.plate, t.fee, t.pay_fee, dg.gantry_name, ds.section_code
 FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
 LEFT JOIN jl_data01.ods_lwzxsfsj_fee_records_01_ext e ON e.big_id = t.big_id
 LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
 LEFT JOIN jl_data01.dim_section ds ON ds.section_id = dg.section_id
 {fee_where_typ} ORDER BY t.transtime DESC LIMIT 10""", runs=2))
    sqlres.append(sql_explain(conn, 'fee_multi_condition_90d_list10',
                              f"""SELECT t.big_id, t.transtime, t.plate, t.fee, dg.gantry_name
 FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
 LEFT JOIN jl_data01.ods_lwzxsfsj_fee_records_01_ext e ON e.big_id = t.big_id
 LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
 {fee_where_multi} ORDER BY t.transtime DESC LIMIT 10""", runs=2))
    sqlres.append(sql_explain(conn, 'fee_plate_90d_list10',
                              f"""SELECT t.big_id, t.transtime, t.plate, t.fee, dg.gantry_name
 FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
 LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
 {fee_where_plate} ORDER BY t.transtime DESC LIMIT 10""", runs=2))
    sqlres.append(sql_explain(conn, 'fee_typ_gantry_export10k',
                              f"""SELECT t.big_id, t.transtime, t.plate, t.plate_color, t.trade_type, t.fee, t.pay_fee,
 t.vehicle_class, t.vehicle_type, dg.gantry_name, ds.section_code
 FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
 LEFT JOIN jl_data01.ods_lwzxsfsj_fee_records_01_ext e ON e.big_id = t.big_id
 LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
 LEFT JOIN jl_data01.dim_section ds ON ds.section_id = dg.section_id
 {fee_where_typ} ORDER BY t.transtime DESC LIMIT 10000""", runs=1, timeout='180s'))
    res['sql_explain'] = sqlres
    save(res)
    conn.close()
    log(f'DONE TAG={tag}')


if __name__ == '__main__':
    main()

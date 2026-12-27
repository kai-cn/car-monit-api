#!/usr/bin/env python3
"""优化前后聚焦对比（API 列表/导出、Backend 列表/导出、短片段车牌模糊、SQL 层 A/B）。

复用 66_perf_25m_bench.py 的调用函数与样本发现结果（OUT_DIR/discover-cache.json 或 perf-results.json）。
用法：
  OUT_DIR=<证据目录> TAG=pre25 python3 81_opt_focus_bench.py
  OUT_DIR=<证据目录> TAG=post25 python3 81_opt_focus_bench.py
输出：<OUT>/opt-focus-<TAG>.json 与 <OUT>/logs/opt-focus-<TAG>.log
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

OUT = m.OUT
TAG = os.environ.get('TAG', 'pre')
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
    path = os.path.join(OUT, f'opt-focus-{TAG}.json')
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(res, f, ensure_ascii=False, indent=2)
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    with open(os.path.join(OUT, 'logs', f'opt-focus-{TAG}.log'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(LOG) + '\n')


def load_samples():
    for name in ('discover-cache.json', 'perf-results.json'):
        p = os.path.join(OUT, name)
        if os.path.exists(p):
            d = json.load(open(p, encoding='utf-8'))
            if 'samples' in d:
                return d['samples']
    raise SystemExit('no samples found in OUT_DIR: run 66_perf_25m_bench.py first')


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
            last['error'] = str(body)[:200]
            break
    rec = {'name': name, 'endpoint': path, 'params': params, 'runs': times,
           'median_seconds': round(statistics.median(times), 3) if times else None, **last}
    return rec


def sql_explain(conn, label, sql, runs=2):
    conn.autocommit = True
    cur = conn.cursor()
    cur.execute("SET statement_timeout = '180s'")
    out = {'label': label, 'runs': [], 'sql': sql}
    for i in range(runs):
        t = time.time()
        cur.execute('EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) ' + sql)
        lines = [r[0] for r in cur.fetchall()]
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
    out['median_seconds'] = round(statistics.median(out['runs']), 3)
    log(f'  [sql] {label}: runs={out["runs"]} median={out["median_seconds"]}s '
        f'subplan={out["has_subplan"]} fee_ext={out["has_fee_ext_node"]}')
    return out


def main():
    s = load_samples()
    G_TYP = s['typical_gantry']['gantry_code']
    SEC_TYP = s['typical_gantry']['section_code']
    G_HOT = s['hot_gantry']['gantry_code']
    PLATE = s['plate']
    log(f'=== TAG={TAG} OUT={OUT} gantry={G_TYP} section={SEC_TYP} plate={PLATE} ===')

    res = {'tag': TAG, 'time': time.strftime('%Y-%m-%d %H:%M:%S'), 'samples': {
        'plate': PLATE, 'typical_gantry': G_TYP, 'typical_section': SEC_TYP, 'hot_gantry': G_HOT}}

    snap_base = {'pageNum': 1, 'pageSize': 10, 'applyTime1': T0, 'applyTime2': T1}
    fee_base = {'pageNum': 1, 'pageSize': 10, 'inApplyTime1': T0, 'inApplyTime2': T1}
    snap_w7 = {**snap_base, 'applyTime1': W7_0, 'applyTime2': W7_1}
    fee_w7 = {**fee_base, 'inApplyTime1': W7_0, 'inApplyTime2': W7_1}

    # ---------- A. API 列表（热态 3 次） ----------
    log('=== A. API list（热态） ===')
    lists = []
    for name, path, params in [
        ('snapshot_time_90d', '/base/snapshotflow/list', dict(snap_base)),
        ('snapshot_time_7d', '/base/snapshotflow/list', dict(snap_w7)),
        ('snapshot_typ_gantry_section_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('snapshot_plate_90d', '/base/snapshotflow/list', {**snap_base, 'platenumber': PLATE}),
        ('fee_time_90d', '/base/feerecords/list', dict(fee_base)),
        ('fee_time_7d', '/base/feerecords/list', dict(fee_w7)),
        ('fee_typ_gantry_section_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('fee_plate_90d', '/base/feerecords/list', {**fee_base, 'vehicleplate': PLATE}),
        ('fitting_time_7d', '/base/fitting/list',
         {'pageNum': 1, 'pageSize': 10, 'startTime': W7_0, 'endTime': W7_1}),
    ]:
        lists.append(warm_case(name, path, params, runs=3))
    res['api_list'] = lists
    save(res)

    # ---------- B. API 导出（1 万行） ----------
    log('=== B. API listToExport ===')
    exports = []
    snap_exp = {**snap_base, 'pageSize': 10000}
    fee_exp = {**fee_base, 'pageSize': 10000}
    for name, path, params in [
        ('snapshot_export_typ_gantry_90d', '/base/snapshotflow/listToExport',
         {**snap_exp, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('snapshot_export_time_90d_cap', '/base/snapshotflow/listToExport', dict(snap_exp)),
        ('fee_export_typ_gantry_90d', '/base/feerecords/listToExport',
         {**fee_exp, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('fee_export_time_90d_cap', '/base/feerecords/listToExport', dict(fee_exp)),
    ]:
        exports.append(m.api_export_case(name, path, params))
    res['api_exports'] = exports
    save(res)

    # ---------- C. Backend 列表与导出 ----------
    log('=== C. Backend 列表/导出 ===')
    token = m.login()
    blog = []
    for name, path, params in [
        ('backend_snapshot_list_typ_gantry_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('backend_fee_list_typ_gantry_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('backend_snapshot_list_time_7d', '/base/snapshotflow/list', dict(snap_w7)),
        ('backend_fee_list_time_7d', '/base/feerecords/list', dict(fee_w7)),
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
                last['error'] = str(body)[:200]
                break
        blog.append({'name': name, 'endpoint': path, 'params': params, 'runs': times,
                     'median_seconds': round(statistics.median(times), 3) if times else None, **last})
    res['backend_lists'] = blog
    bexp = []
    for name, path, params, fn in [
        ('backend_snapshot_export_typ_gantry_90d', '/base/snapshotflow/export',
         {**snap_exp, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, f'snapshot-typ-{TAG}.xlsx'),
        ('backend_fee_export_typ_gantry_90d', '/base/feerecords/export',
         {**fee_exp, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}, f'fee-typ-{TAG}.xlsx'),
        ('backend_snapshot_export_time_90d_cap', '/base/snapshotflow/export',
         dict(snap_exp), f'snapshot-time-{TAG}.xlsx'),
        ('backend_fee_export_time_90d_cap', '/base/feerecords/export',
         dict(fee_exp), f'fee-time-{TAG}.xlsx'),
    ]:
        bexp.append(m.backend_export_case(name, path, token, params, fn))
    res['backend_exports'] = bexp
    save(res)

    # ---------- D. 短片段车牌模糊（trail） ----------
    log('=== D. trail 短片段车牌模糊 ===')
    suffix = s.get('trail_plate', PLATE)[-3:]
    frag = []
    for name, w0, w1, to in [
        ('fitting_envehicleid_suffix3_7d', W7_0, W7_1, 90),
        ('fitting_envehicleid_suffix3_90d', T0, T1, 120),
    ]:
        st, body, dt = m.api_call('/base/fitting/list',
                                  {'pageNum': 1, 'pageSize': 10, 'envehicleid': suffix,
                                   'startTime': w0, 'endTime': w1}, timeout=to)
        rec = {'name': name, 'suffix': suffix, 'http': st, 'seconds': round(dt, 3),
               'total': body.get('total') if isinstance(body, dict) else None,
               'rows': len(body.get('rows') or []) if isinstance(body, dict) else None}
        if st != 200:
            rec['error'] = str(body)[:200]
        frag.append(rec)
        log(f'  [frag] {name}: http={st} {dt:.3f}s total={rec["total"]} rows={rec["rows"]}')
    res['trail_fragment'] = frag
    save(res)

    # ---------- E. SQL 层 A/B（子查询 vs JOIN、fee_ext 消除、jit） ----------
    log('=== E. SQL 层 A/B ===')
    conn = psycopg.connect(**PG)
    sqlres = []
    snap_list_cols = """t.big_id, COALESCE((SELECT cm.raw_value FROM jl_data01.opt2_code_map cm WHERE cm.domain='datasource' AND cm.code=t.datasource LIMIT 1), t.datasource::text) AS datasource,
 COALESCE((SELECT cm.raw_value FROM jl_data01.opt2_code_map cm WHERE cm.domain='cameratype' AND cm.code=t.cameratype LIMIT 1), t.cameratype::text) AS cameratype,
 (SELECT cm.raw_value FROM jl_data01.opt2_code_map cm WHERE cm.domain='car_brand' AND cm.code=t.car_brand LIMIT 1) AS carbrand,
 t.plate, t.snapshottime, dg.gantry_name, ds.section_code"""
    snap_join_cols = """t.big_id, COALESCE(cm_ds.raw_value, t.datasource::text) AS datasource,
 COALESCE(cm_ct.raw_value, t.cameratype::text) AS cameratype,
 cm_cb.raw_value AS carbrand,
 t.plate, t.snapshottime, dg.gantry_name, ds.section_code"""
    snap_from = """FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode t
 LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
 LEFT JOIN jl_data01.dim_section ds ON ds.section_id = COALESCE(t.section_id, dg.section_id)"""
    snap_from_join = snap_from + """
 LEFT JOIN jl_data01.opt2_code_map cm_ds ON cm_ds.domain='datasource' AND cm_ds.code=t.datasource
 LEFT JOIN jl_data01.opt2_code_map cm_ct ON cm_ct.domain='cameratype' AND cm_ct.code=t.cameratype
 LEFT JOIN jl_data01.opt2_code_map cm_cb ON cm_cb.domain='car_brand' AND cm_cb.code=t.car_brand"""
    snap_where = f"""WHERE t.gantry_id = (SELECT gantry_id FROM jl_data01.dim_gantry WHERE gantry_code='{G_TYP}')
 AND ds.section_code IN ('{SEC_TYP}') AND t.snapshottime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
 AND t.snapshottime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS') ORDER BY t.snapshottime DESC LIMIT 10000"""
    sqlres.append(sql_explain(conn, 'snapshot_export10k_subquery',
                              f'SELECT {snap_list_cols} {snap_from} {snap_where}'))
    sqlres.append(sql_explain(conn, 'snapshot_export10k_joincodemap',
                              f'SELECT {snap_join_cols} {snap_from_join} {snap_where}'))
    fee_where = f"""WHERE t.gantry_id = (SELECT gantry_id FROM jl_data01.dim_gantry WHERE gantry_code='{G_TYP}')
 AND t.transtime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
 AND t.transtime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')
 ORDER BY t.transtime DESC LIMIT 10000"""
    sqlres.append(sql_explain(conn, 'fee_export10k_subquery',
                              f"""SELECT t.big_id, (SELECT cm.raw_value FROM jl_data01.opt2_code_map cm WHERE cm.domain='fee_rate_version' AND cm.code=t.rate_version LIMIT 1) AS rateversion,
 t.plate, t.fee, t.pay_fee, t.transtime, dg.gantry_name
 FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
 LEFT JOIN jl_data01.ods_lwzxsfsj_fee_records_01_ext e ON e.big_id = t.big_id
 LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id {fee_where}"""))
    sqlres.append(sql_explain(conn, 'fee_export10k_joincodemap',
                              f"""SELECT t.big_id, cm_rv.raw_value AS rateversion,
 t.plate, t.fee, t.pay_fee, t.transtime, dg.gantry_name
 FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
 LEFT JOIN jl_data01.ods_lwzxsfsj_fee_records_01_ext e ON e.big_id = t.big_id
 LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
 LEFT JOIN jl_data01.opt2_code_map cm_rv ON cm_rv.domain='fee_rate_version' AND cm_rv.code=t.rate_version {fee_where}"""))
    # jit on/off 对比（snapshot 90d count）
    conn.autocommit = True
    cur = conn.cursor()
    cur.execute("SET statement_timeout = '180s'")
    for jit in ('on', 'off'):
        cur.execute(f'SET jit = {jit}')
        vals = []
        for _ in range(2):
            t = time.time()
            cur.execute(f"EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode t WHERE t.snapshottime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS') AND t.snapshottime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')")
            lines = [r[0] for r in cur.fetchall()]
            ms = None
            for ln in lines:
                if ln.strip().startswith('Execution Time'):
                    ms = float(ln.split(':')[1].strip().split()[0])
            vals.append(round((ms / 1000.0) if ms is not None else (time.time() - t), 3))
        sqlres.append({'label': f'snapshot_90d_count_jit_{jit}', 'runs': vals,
                       'median_seconds': round(statistics.median(vals), 3)})
        log(f'  [jit={jit}] snapshot_90d_count runs={vals}')
    cur.execute('SET jit = on')
    conn.close()
    res['sql_ab'] = sqlres
    save(res)
    log(f'DONE TAG={TAG}')


if __name__ == '__main__':
    main()

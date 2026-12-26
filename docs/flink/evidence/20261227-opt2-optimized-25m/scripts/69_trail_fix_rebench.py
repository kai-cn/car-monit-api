#!/usr/bin/env python3
"""ZdataTrailFittingMapper 修复后（envehicleid concat 参数类型 + ById 索引查询）复测。

前置：
  1. 66_perf_25m_bench.py 已完成（读取其 samples，且基线数据已保存在 perf-results.json / api_list）。
  2. 已用修复后的 ZdataTrailFittingMapper.xml 重新打包并重启 API（:9902）。

输出：perf-trail-fix.json，并将结果写入 perf-results.json['trail_fix_after']（不覆盖修复前记录）。
"""
import json
import os
import statistics
import subprocess
import time

import psycopg

from importlib.util import spec_from_file_location, module_from_spec

HERE = os.path.dirname(os.path.abspath(__file__))
spec = spec_from_file_location('bench66', os.path.join(HERE, '66_perf_25m_bench.py'))
m = module_from_spec(spec)
spec.loader.exec_module(m)

OUT = m.OUT
T0, T1 = m.T0, m.T1
W7_0, W7_1 = m.W7_0, m.W7_1


def detail_case(name, path):
    rec = {'name': name, 'path': path, 'runs': []}
    for i in range(3):
        st, body, dt = m.api_call(path, {})
        data = body.get('data') if isinstance(body, dict) else None
        cid = data.get('cid') if isinstance(data, dict) else None
        bid = data.get('bigId') if isinstance(data, dict) else None
        rec['runs'].append({'http': st, 'seconds': round(dt, 3),
                            'has_data': isinstance(data, dict) and bool(data),
                            'cid': cid, 'bigId': bid})
        m.log(f"  [{name}] run{i+1}: http={st} {dt:.3f}s cid={cid} bigId={bid}")
    times = [r['seconds'] for r in rec['runs'] if r['http'] == 200]
    if times:
        rec['median_seconds'] = round(statistics.median(times), 3)
    return rec


def main():
    res_path = os.path.join(OUT, 'perf-results.json')
    results = json.load(open(res_path, encoding='utf-8'))
    s = results['samples']
    plate = s['trail_plate']
    cid_hex = s['trail_sample_cid']
    out = {'trail_plate': plate, 'trail_sample_cid': cid_hex, 'cases': []}

    m.log('=== F. 修复后 trailfitting 接口复测 ===')
    # 1. 详情：按 cid hex 与按 bigId（修复前 142s 全表扫描）
    # 先按 bigId 走 API 拿到该样本 big_id
    st, body, dt = m.api_call('/base/fitting/list',
                              {'pageNum': 1, 'pageSize': 1, 'startTime': T0, 'endTime': T1})
    sample_bid = None
    if st == 200 and isinstance(body, dict) and body.get('rows'):
        sample_bid = body['rows'][0].get('bigId')
    out['sample_big_id'] = sample_bid

    d_cid = detail_case('fitting_detail_by_cid_after', '/base/fitting/' + cid_hex)
    d_cid['expected_cid'] = cid_hex
    out['cases'].append(d_cid)
    if sample_bid:
        out['cases'].append(detail_case('fitting_detail_by_big_id_after', '/base/fitting/' + str(sample_bid)))

    # 2. envehicleid / exvehicleid 模糊 LIKE（修复前 500: could not determine data type of parameter $1）
    like_cases = [
        ('fitting_envehicleid_like_7d_after', 'envehicleid', plate, W7_0, W7_1, True, 3),
        ('fitting_envehicleid_like_90d_after', 'envehicleid', plate, T0, T1, False, 2),
        ('fitting_envehicleid_partial_like_7d_after', 'envehicleid', plate[-3:], W7_0, W7_1, False, 3),
        ('fitting_exvehicleid_like_7d_after', 'exvehicleid', plate, W7_0, W7_1, False, 2),
    ]
    for name, key, val, t0, t1, cold, wr in like_cases:
        m.log(f'[API list after] {name}')
        rec = m.api_case(name, '/base/fitting/list',
                         {'pageNum': 1, 'pageSize': 10, key: val, 'startTime': t0, 'endTime': t1},
                         cold=cold, warm_runs=wr)
        out['cases'].append(rec)

    # 3. SQL 计划佐证
    conn = psycopg.connect(**m.PG)
    cur = conn.cursor()
    cur.execute('SET statement_timeout = 0')
    plans = []
    plans.append(m.explain_sql(
        'after_detail_cid_btree',
        f"SELECT t.big_id, t.cid, t.extime FROM jl_data01.zdata_trail_fitting t WHERE t.cid = decode('{cid_hex}', 'hex')",
        cur))
    plans.append(m.explain_sql(
        'after_envehicleid_like_7d_count',
        f"SELECT count(0) FROM jl_data01.zdata_trail_fitting t WHERE t.plate LIKE '%{plate[-3:]}%' "
        f"AND t.extime >= '{W7_0}' AND t.extime <= '{W7_1}'", cur))
    out['explain_after'] = plans
    with open(os.path.join(OUT, 'perf-trail-fix.json'), 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
    results['trail_fix_after'] = out
    with open(res_path, 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=2)
    m.log('DONE -> perf-trail-fix.json 与 perf-results.json.trail_fix_after')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

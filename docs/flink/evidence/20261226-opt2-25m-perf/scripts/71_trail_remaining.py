#!/usr/bin/env python3
"""补全 trailfitting 修复后复测结果（69 在 90d LIKE 600s 超时后被人工终止，本脚本归档其已测项并补齐轻量项）。

90d 全车牌 `LIKE '%...%'` 已实测 warm1 客户端 600.071s 超时（服务端 Merge Append PK 逆序+随机回表仍未跑完），
不再重复触发该超慢查询，直接保留 69 实测记录与纯 EXPLAIN 计划证据。
"""
import json
import os
import re
import statistics

import psycopg

from importlib.util import spec_from_file_location, module_from_spec

HERE = os.path.dirname(os.path.abspath(__file__))
spec = spec_from_file_location('bench66', os.path.join(HERE, '66_perf_25m_bench.py'))
m = module_from_spec(spec)
spec.loader.exec_module(m)


def parse_69_log(path):
    order = []
    store = {}
    last_api_name = None

    def get(name, kind):
        if name not in store:
            store[name] = ({'name': name, 'runs': []} if kind == 'detail'
                           else {'name': name, 'runs': [], 'cold_attempts': []})
            order.append(name)
        return store[name]

    for line in open(path, encoding='utf-8'):
        md = re.search(r'\[(fitting_detail_\w+)\] run(\d+): http=(\d+) ([\d.]+)s cid=(\S+) bigId=(\d+)', line)
        if md:
            name, run, http, sec, cid, bid = md.groups()
            get(name, 'detail')['runs'].append(
                {'http': int(http), 'seconds': float(sec), 'cid': cid, 'bigId': int(bid)})
            continue
        ma = re.search(r'\[(cold|warm\d)\] (\S+): http=(\S+) ([\d.]+)s total=(\S+) rows=(\S+)', line)
        if ma:
            kind, name, http, sec, total, rows = ma.groups()
            rec = get(name, 'api')
            last_api_name = name
            entry = {'http': int(http) if http.lstrip('-').isdigit() else http,
                     'seconds': float(sec),
                     'total': None if total == 'None' else int(total),
                     'rows': None if rows == 'None' else int(rows)}
            if kind == 'cold':
                rec['cold'] = entry
            else:
                rec['runs'].append(entry)
            continue
        mc = re.search(r'\[cold\] attempt (\d+) failed http=(\d+)', line)
        if mc and last_api_name:
            get(last_api_name, 'api')['cold_attempts'].append({'attempt': int(mc.group(1)), 'http': int(mc.group(2))})
        mlist = re.search(r'\[API list after\] (\S+)', line)
        if mlist:
            last_api_name = mlist.group(1)

    out = []
    for name in order:
        rec = store[name]
        times = [r['seconds'] for r in rec['runs'] if r['http'] == 200]
        if times:
            rec['warm_median_seconds'] = round(statistics.median(times), 3)
            rec['warm_min_seconds'] = round(min(times), 3)
            rec['warm_max_seconds'] = round(max(times), 3)
        if name.startswith('fitting_detail') and rec['runs']:
            rec['expected_cid'] = rec['runs'][0]['cid']
            rec['all_cid_matched'] = all(r['cid'] == rec['expected_cid'] for r in rec['runs'])
        if not rec.get('cold_attempts'):
            rec.pop('cold_attempts', None)
        out.append(rec)
    return out


def main():
    res_path = os.path.join(m.OUT, 'perf-results.json')
    results = json.load(open(res_path, encoding='utf-8'))
    s = results['samples']
    plate = s['trail_plate']

    cases = parse_69_log(os.path.join(m.OUT, 'logs', '69-trail-fix.log'))
    # 将 90d 模糊查询 warm1 600s 客户端超时如实写入记录（69 脚本该用例 cold=False, warm_runs=2）
    for c in cases:
        if c['name'] == 'fitting_envehicleid_like_90d_after':
            c['endpoint'] = '/base/fitting/list'
            c['params'] = {'envehicleid': plate, 'startTime': m.T0, 'endTime': m.T1}
            c['runs'] = [{'http': -1, 'seconds': 600.071, 'total': None, 'rows': None,
                          'error': 'urllib read timeout after 600s on warm1; PG 端 Merge Append 查询在客户端断开后仍继续执行'}]
            c['note'] = ('69 配置 cold=False, warm_runs=2：20:31:05 发起 warm1，20:41:05 客户端 600.071s 超时；'
                         '随后自动发起的 warm2 与 warm1 孤儿查询叠加，人工终止 69 并 pg_cancel_backend 清理，故无 warm2 记录。'
                         'warm_median_seconds 不统计非 200 请求。')
            c.pop('warm_median_seconds', None)

    m.log('=== 71. 补测剩余轻量 trailfitting 修复后项 ===')
    extra = [
        ('fitting_envehicleid_partial_like_7d_after', 'envehicleid', plate[-3:], m.W7_0, m.W7_1, 3),
        ('fitting_exvehicleid_like_7d_after', 'exvehicleid', plate, m.W7_0, m.W7_1, 2),
    ]
    for name, key, val, t0, t1, wr in extra:
        rec = m.api_case(name, '/base/fitting/list',
                         {'pageNum': 1, 'pageSize': 10, key: val, 'startTime': t0, 'endTime': t1},
                         cold=False, warm_runs=wr)
        cases.append(rec)

    # 纯 EXPLAIN 佐证 90d LIKE 超慢计划（不执行）
    conn = psycopg.connect(**m.PG)
    conn.autocommit = True
    cur = conn.cursor()
    cur.execute("SET statement_timeout = '60s'")
    cur.execute(f"""EXPLAIN (COSTS true)
        SELECT t.big_id FROM jl_data01.zdata_trail_fitting t
        WHERE t.plate LIKE '%{plate}%' AND t.extime >= '{m.T0}' AND t.extime <= '{m.T1}'
        ORDER BY t.big_id DESC LIMIT 10""")
    plan90 = '\n'.join(r[0] for r in cur.fetchall())
    summary90 = {'merge_append_pkeys': plan90.count('pkey on zdata_trail_fitting'),
                 'sort_key_big_id_desc': 'Sort Key: t.big_id DESC' in plan90,
                 'plan_head': plan90.splitlines()[:8]}
    m.log('90d envehicleid LIKE plan: Merge Append PK 分区数=' + str(summary90['merge_append_pkeys']))

    detail_plan = None
    dp_path = os.path.join(m.OUT, 'explain-detail-after.json')
    if os.path.exists(dp_path):
        detail_plan = json.load(open(dp_path, encoding='utf-8'))

    out = {'trail_plate': plate, 'trail_sample_cid': s['trail_sample_cid'], 'cases': cases,
           'explain_90d_like_no_exec': summary90, 'explain_detail_after': detail_plan}
    with open(os.path.join(m.OUT, 'perf-trail-fix.json'), 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
    results['trail_fix_after'] = out
    with open(res_path, 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=2)
    m.log('DONE -> trail_fix_after 已写入 perf-results.json')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

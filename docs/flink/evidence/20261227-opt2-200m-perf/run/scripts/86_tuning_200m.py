#!/usr/bin/env python3
"""2 亿 feerecords 上的 PG 会话参数 / 计划敏感性 A/B（EXPLAIN ANALYZE, BUFFERS）。

测试项：
  - jit on/off（宽时间 count、多条件列表、1 万行导出）
  - max_parallel_workers_per_gather 0/2/4（宽时间 count 90d/7d、导出）
  - work_mem 128MB/256MB（导出排序/哈希）
  - random_page_cost 1.1 vs 4.0（计划选择对比，观察是否改变计划）
用法：OUT_DIR=<证据目录> python3 deploy/repro/86_tuning_200m.py [--quick]
输出：<OUT>/tuning-200m.json 与 <OUT>/logs/tuning-200m.log
"""
import json
import os
import statistics
import time

import psycopg

OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261227-opt2-200m-perf/run')
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
T0, T1 = '2025-09-01 00:00:00', '2025-11-30 23:59:59'
W7_0, W7_1 = '2025-11-24 00:00:00', '2025-11-30 23:59:59'
LOG = []


def log(msg):
    line = f"[{time.strftime('%H:%M:%S')}] {msg}"
    print(line, flush=True)
    LOG.append(line)


def save(res):
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, 'tuning-200m.json'), 'w', encoding='utf-8') as f:
        json.dump(res, f, ensure_ascii=False, indent=2)
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    with open(os.path.join(OUT, 'logs', 'tuning-200m.log'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(LOG) + '\n')


def main():
    quick = '--quick' in os.environ.get('QUICK', '')
    cache = json.load(open(os.path.join(OUT, 'discover-cache.json'), encoding='utf-8'))
    s = cache['samples']
    G_TYP, SEC_TYP = s['typical_gantry']['gantry_code'], s['typical_gantry']['section_code']
    VPC, VTT = s['plate_color'], s['trade_type']

    conn = psycopg.connect(**PG)
    conn.autocommit = True
    cur = conn.cursor()
    cur.execute("SET statement_timeout='300s'")

    w_typ = (f"WHERE t.gantry_id = (SELECT gantry_id FROM jl_data01.dim_gantry WHERE gantry_code='{G_TYP}') "
             f"AND t.transtime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS') "
             f"AND t.transtime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')")
    w_multi = w_typ + f" AND t.plate_color={VPC}::smallint AND t.trade_type={VTT}::smallint"
    queries = {
        'count_90d': f"SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 t WHERE t.transtime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS') AND t.transtime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')",
        'count_7d': f"SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 t WHERE t.transtime >= to_timestamp('{W7_0}','yyyy-mm-dd HH24:MI:SS') AND t.transtime <= to_timestamp('{W7_1}','yyyy-mm-dd HH24:MI:SS')",
        'list10_multi': f"""SELECT t.big_id, t.transtime, t.plate, t.fee, dg.gantry_name
 FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
 LEFT JOIN jl_data01.ods_lwzxsfsj_fee_records_01_ext e ON e.big_id = t.big_id
 LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
 {w_multi} ORDER BY t.transtime DESC LIMIT 10""",
        'export10k_typ': f"""SELECT t.big_id, t.transtime, t.plate, t.plate_color, t.trade_type, t.fee, t.pay_fee,
 t.vehicle_class, t.vehicle_type, dg.gantry_name, ds.section_code
 FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
 LEFT JOIN jl_data01.ods_lwzxsfsj_fee_records_01_ext e ON e.big_id = t.big_id
 LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
 LEFT JOIN jl_data01.dim_section ds ON ds.section_id = dg.section_id
 {w_typ} ORDER BY t.transtime DESC LIMIT 10000""",
    }
    combos = [
        ('default', []),
        ('jit_off', ['SET jit = off']),
        ('parallel_0', ['SET max_parallel_workers_per_gather = 0']),
        ('parallel_4', ['SET max_parallel_workers_per_gather = 4']),
        ('work_mem_256', ['SET work_mem = \'256MB\'']),
        ('rpc_4.0', ['SET random_page_cost = 4.0']),
    ]
    if quick:
        combos = combos[:3]
    res = {'samples': {'gantry': G_TYP, 'section': SEC_TYP, 'plate_color': VPC, 'trade_type': VTT},
           'time': time.strftime('%Y-%m-%d %H:%M:%S'), 'results': []}
    for label, sets in combos:
        log(f'=== combo {label} ===')
        for stmt in sets:
            cur.execute(stmt)
        for qname, sql in queries.items():
            runs, plan_head = [], ''
            for i in range(2):
                t = time.time()
                try:
                    cur.execute('EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) ' + sql)
                    lines = [r[0] for r in cur.fetchall()]
                except Exception as e:
                    runs.append(None)
                    plan_head = 'ERROR ' + str(e)[:200]
                    break
                ms = None
                for ln in lines:
                    if ln.strip().startswith('Execution Time'):
                        ms = float(ln.split(':')[1].strip().split()[0])
                runs.append(round((ms / 1000.0) if ms is not None else time.time() - t, 3))
                if i == 0:
                    plan_head = ' | '.join(l.strip() for l in lines[:4])
            rec = {'combo': label, 'query': qname, 'runs': runs,
                   'median_seconds': round(statistics.median([r for r in runs if r is not None]), 3) if any(r is not None for r in runs) else None,
                   'plan_head': plan_head[:300]}
            res['results'].append(rec)
            log(f"  {qname}: runs={runs} median={rec['median_seconds']}s")
        for stmt in reversed(sets):
            key = stmt.split('=')[0].replace('SET', '').strip()
            default = {'jit': 'on', 'max_parallel_workers_per_gather': '2', 'work_mem': '128MB',
                       'random_page_cost': '1.1'}.get(key)
            if default:
                cur.execute(f"SET {key} = '{default}'")
        save(res)
    conn.close()
    log('DONE')


if __name__ == '__main__':
    main()

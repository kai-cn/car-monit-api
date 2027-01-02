#!/usr/bin/env python3
"""采集每个用例 count / page SQL 的 EXPLAIN (COSTS OFF) 计划。

输出：<EV>/plans/<key>-<count|page>.txt 与 <EV>/query-plans.json
只读操作，不执行真实查询。
"""
import json
import os
import subprocess
from pathlib import Path

EV = os.environ.get('PERF_EV_DIR') or str(Path(__file__).resolve().parent.parent)
PG_HOST = os.environ.get('PGHOST', '127.0.0.1')
PG_USER = os.environ.get('PGUSER', 'postgres')
PG_DB = os.environ.get('PGDATABASE', 'traffic')
PG_ENV = dict(os.environ, PGPASSWORD=os.environ.get('PGPASSWORD', 'postgres'))

os.makedirs(f'{EV}/plans', exist_ok=True)


def main():
    data = json.load(open(f'{EV}/cases.json'))
    out = []
    for c in data['cases']:
        w = c['whereSql']
        if c['kind'] == 'snap':
            frm = 'jl_data01.ods_rt_szdn_snapshot_flow_addcode t'
            order = 't.snapshottime desc'
        else:
            frm = 'jl_data01.ods_lwzxsfsj_fee_records_01 t left join jl_data01.ods_szdn_gantry g ON t.gantryid = g.gantry_code'
            order = 't.transtime desc'
        for kind, sql in [('count', f'SELECT count(*) FROM {frm} WHERE {w}'),
                          ('page', f'SELECT t.big_id FROM {frm} WHERE {w} ORDER BY {order} LIMIT 10 OFFSET 0')]:
            r = subprocess.run(['psql', '-h', PG_HOST, '-U', PG_USER, '-d', PG_DB, '-At', '-c',
                                f'EXPLAIN (COSTS OFF) {sql};'],
                               env=PG_ENV, capture_output=True, text=True)
            plan = r.stdout.strip()
            fn = f"{c['key']}-{kind}.txt"
            open(f'{EV}/plans/{fn}', 'w').write(plan + '\n')
            lines = [l for l in plan.splitlines() if l.strip()]
            root = [l for l in lines if l.strip().startswith(
                ('Seq Scan', 'Index', 'Bitmap', 'Sort', 'Aggregate', 'Hash', 'Nested', 'Limit'))]
            out.append({'case': c['key'], 'sqlKind': kind, 'planRoot': root[:4], 'plan': plan})
    json.dump(out, open(f'{EV}/query-plans.json', 'w'), ensure_ascii=False, indent=2)
    for o in out:
        if o['sqlKind'] == 'page':
            print(o['case'], '->', ' | '.join(o['planRoot'])[:200])


if __name__ == '__main__':
    main()

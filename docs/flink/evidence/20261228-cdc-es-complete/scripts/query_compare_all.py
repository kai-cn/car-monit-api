#!/usr/bin/env python3
"""feerecords 页面多条件模糊查询：ES(9902) vs PG(9903) API，并补充 PG 直连 SQL 等价模糊查询与 ES 精确计数。

说明：legacy 路径的 vehicleplate 条件为 `t.plate = #{vehicleplate}`（精确匹配，见 OdsLwzxsfsjFeeRecords01Mapper.xml），
而 ES 路径对 vehicleplate 走 plate_norm 包含匹配（fuzzy，>=2 字符）。因此同一请求在两条路径上的语义不同：
- 精确车牌：两条路径 total 应一致；
- 模糊车牌：ES 返回模糊命中，legacy 返回 0；此脚本额外用 PG SQL LIKE 测出“若 PG 支持模糊”的真实耗时与命中数，用于对照。
"""
import json, time, urllib.parse, urllib.request, statistics
import psycopg

TOK = 'cmt-internal-token-2026-opt2'
OUT = '/workspace/evidence/20261228-cdc-es-complete/query-compare/api-compare-ext.json'
DSN = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
ES = 'http://127.0.0.1:9200'
START_MS, END_MS = 1764432000000, 1764518400000  # 2025-11-30 00:00:00 ~ 2025-12-01 00:00:00 +08

BASE = {'pageNum': 1, 'pageSize': 10,
        'inApplyTime1': '2025-11-30 00:00:00', 'inApplyTime2': '2025-11-30 23:59:59'}

# (name, extra_params, sql_plate_mode, sql_plate_value)
CASES = [
    ('时间窗 only', {}, None, None),
    ('时间窗+颜色=1', {'plateColor': '1'}, None, None),
    ('时间窗+完整车牌赣CTF0PE', {'vehicleplate': '赣CTF0PE'}, 'exact', '赣CTF0PE'),
    ('时间窗+完整车牌+颜色=1', {'vehicleplate': '赣CTF0PE', 'plateColor': '1'}, 'exact', '赣CTF0PE'),
    ('时间窗+车牌模糊FW8F', {'vehicleplate': 'FW8F'}, 'like', 'FW8F'),
    ('时间窗+车牌模糊CTF', {'vehicleplate': 'CTF'}, 'like', 'CTF'),
    ('时间窗+车牌模糊CTF+颜色=1', {'vehicleplate': 'CTF', 'plateColor': '1'}, 'like', 'CTF'),
]

def call(port, params):
    url = f'http://127.0.0.1:{port}/api/v1/internal/base/feerecords/list?' + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={'X-Internal-Token': TOK})
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            b = json.loads(r.read())
        ms = round((time.time() - t) * 1000, 1)
        rows = b.get('rows') or []
        return {'http': r.status, 'ms': ms, 'code': b.get('code'), 'total': b.get('total'),
                'rows': len(rows), 'first_plate': (rows[0].get('vehicleplate') if rows else None)}
    except Exception as e:
        return {'http': 'ERR', 'ms': round((time.time() - t) * 1000, 1), 'err': str(e)[:200]}

def pg_sql(mode, value, color):
    where = ["transtime >= '2025-11-30 00:00:00'", "transtime <= '2025-11-30 23:59:59'"]
    args = []
    if mode == 'exact':
        where.append('plate = %s'); args.append(value)
    elif mode == 'like':
        where.append('plate LIKE %s'); args.append('%' + value + '%')
    if color:
        where.append('plate_color = %s'); args.append(int(color))
    w = ' AND '.join(where)
    t = time.time()
    with psycopg.connect(**DSN, autocommit=True) as conn:
        with conn.cursor() as cur:
            cur.execute(f'SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 t WHERE {w}', args)
            total = cur.fetchone()[0]
            cur.execute(f'SELECT big_id, plate FROM jl_data01.ods_lwzxsfsj_fee_records_01 t WHERE {w} LIMIT 10', args)
            rows = cur.fetchall()
    ms = round((time.time() - t) * 1000, 1)
    return {'ms': ms, 'total': total, 'rows': len(rows), 'first_plate': rows[0][1] if rows else None}

def es_count(params):
    filt = [{'range': {'transtime': {'gte': START_MS, 'lt': END_MS}}}]
    if params.get('plateColor'):
        filt.append({'term': {'plate_color_code': str(params['plateColor'])}})
    if params.get('vehicleplate'):
        p = params['vehicleplate']
        # 完整车牌（长度>=7）按 plate_norm 精确，其余按 wildcard 包含，与 ES 查询路径语义近似
        if len(p) >= 7:
            filt.append({'term': {'plate_norm': p}})
        else:
            filt.append({'wildcard': {'plate_norm': f'*{p}*'}})
    body = {'query': {'bool': {'filter': filt}}}
    req = urllib.request.Request(ES + '/fee-records-v2-read/_count', data=json.dumps(body).encode(),
                                 headers={'Content-Type': 'application/json'})
    t = time.time()
    with urllib.request.urlopen(req, timeout=60) as r:
        b = json.loads(r.read())
    return {'ms': round((time.time() - t) * 1000, 1), 'total': b.get('count')}

def main():
    out = {'note': 'ES=9902(TRAFFIC_QUERY_ENGINE=es) PG=9903(legacy); 窗口 2025-11-30 全天(PG 1,114,566 行, ES 同窗 1,114,566 文档); '
                   'ES API total 受 traffic.query.total-hits-cap=10000 截断', 'cases': []}
    with psycopg.connect(**DSN, autocommit=True) as conn:
        with conn.cursor() as cur:
            cur.execute("select count(*) from jl_data01.ods_lwzxsfsj_fee_records_01 where transtime>='2025-11-30' and transtime<'2025-12-01'")
            out['pg_day_rows'] = cur.fetchone()[0]
    for name, extra, mode, val in CASES:
        p = dict(BASE); p.update(extra)
        rec = {'case': name, 'params': extra}
        for label, port in (('es_api', 9902), ('pg_api', 9903)):
            runs = [call(port, p) for _ in range(5)]
            ok = [r for r in runs if 'err' not in r]
            last = ok[-1] if ok else runs[-1]
            rec[label] = {
                'median_ms': round(statistics.median([r['ms'] for r in ok]), 1) if ok else None,
                'min_ms': min([r['ms'] for r in ok]) if ok else None,
                'http': last.get('http'), 'code': last.get('code'),
                'total': last.get('total'), 'rows': last.get('rows'),
                'first_plate': last.get('first_plate'), 'err': last.get('err'),
            }
        sql_runs = [pg_sql(mode, val, extra.get('plateColor')) for _ in range(3)]
        rec['pg_sql'] = {
            'mode': mode or 'none',
            'median_ms': round(statistics.median([r['ms'] for r in sql_runs]), 1),
            'total': sql_runs[-1]['total'], 'rows': sql_runs[-1]['rows'],
            'first_plate': sql_runs[-1]['first_plate'],
        }
        try:
            ec = es_count(p)
            rec['es_count'] = ec
        except Exception as e:
            rec['es_count'] = {'err': str(e)[:200]}
        out['cases'].append(rec)
    with open(OUT, 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=1)
    for c in out['cases']:
        print(f"{c['case']} | ES {c['es_api']['median_ms']}ms total={c['es_api']['total']} (es_count={c['es_count'].get('total')})"
              f" | PG-API {c['pg_api']['median_ms']}ms total={c['pg_api']['total']}"
              f" | PG-SQL({c['pg_sql']['mode']}) {c['pg_sql']['median_ms']}ms total={c['pg_sql']['total']}")

if __name__ == '__main__':
    main()

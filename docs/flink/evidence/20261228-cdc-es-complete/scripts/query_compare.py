#!/usr/bin/env python3
"""feerecords 页面多条件模糊查询：ES 路径(9902) vs PG 路径(9903) 实测对比。"""
import json, time, urllib.parse, urllib.request, urllib.error, statistics

TOK = 'cmt-internal-token-2026-opt2'
OUT = '/workspace/evidence/20261228-cdc-es-complete/query-compare/api-compare.json'

BASE = {'pageNum': 1, 'pageSize': 10,
        'inApplyTime1': '2025-11-30 00:00:00', 'inApplyTime2': '2025-11-30 23:59:59'}

CASES = [
    ('时间窗 only', {}),
    ('时间窗+车牌模糊FW8F', {'vehicleplate': 'FW8F'}),
    ('时间窗+车牌模糊CTF', {'vehicleplate': 'CTF'}),
    ('时间窗+颜色=1', {'plateColor': '1'}),
    ('时间窗+车牌模糊FW8F+颜色=1', {'vehicleplate': 'FW8F', 'plateColor': '1'}),
    ('时间窗+完整车牌赣CTF0PE', {'vehicleplate': '赣CTF0PE'}),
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
                'rows': len(rows),
                'ids': [str(x.get('bigId')) for x in rows[:3]],
                'first_plate': (rows[0].get('vehicleplate') if rows else None)}
    except Exception as e:
        return {'http': 'ERR', 'ms': round((time.time() - t) * 1000, 1), 'err': str(e)[:200]}

def main():
    out = {'cases': [], 'note': 'ES=9902(traffic.query.engine=es) PG=9903(legacy); 数据窗口 2025-11-30 全天 (PG 1,114,566 行, ES 同窗回填 1,114,566 文档)'}
    for name, extra in CASES:
        p = dict(BASE); p.update(extra)
        rec = {'case': name, 'params': extra}
        for label, port in (('es', 9902), ('pg', 9903)):
            runs = [call(port, p) for _ in range(3)]
            ok = [r for r in runs if 'err' not in r]
            last = ok[-1] if ok else runs[-1]
            rec[label] = {
                'median_ms': round(statistics.median([r['ms'] for r in ok]), 1) if ok else None,
                'best_ms': min([r['ms'] for r in ok]) if ok else None,
                'http': last.get('http'), 'code': last.get('code'),
                'total': last.get('total'), 'rows': last.get('rows'),
                'ids': last.get('ids'), 'first_plate': last.get('first_plate'),
                'err': last.get('err'),
            }
        out['cases'].append(rec)
    with open(OUT, 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=1)
    for c in out['cases']:
        print(c['case'], '| es', c['es']['median_ms'], 'ms total', c['es']['total'], '| pg', c['pg']['median_ms'], 'ms total', c['pg']['total'])

if __name__ == '__main__':
    main()

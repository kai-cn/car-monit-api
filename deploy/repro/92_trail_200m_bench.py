#!/usr/bin/env python3
"""opt2 trail_fitting（zdata_trail_fitting，2 亿行、月分区）历史轨迹多条件查询性能实测。

数据：flink-trail-simulator --mode=bulk --opt2=true --tables=trail --seed-trails=true，2 亿行。
覆盖：
  S. 数据画像与样本发现（行数/时间范围/热门车牌/样本 cid+big_id/站点/车型）
  A. API 内部 list（/api/v1/internal/base/fitting/list）：时间 1d/7d/30d/90d、车牌精确、短片段 LIKE(trgm)、
     入口站、入口+出口站、车牌+时间+入口站、车型+车种、深分页
  B. API 详情（/base/fitting/{cid}、/base/fitting/{big_id}）与 /base/sysutil/carTrackQueryByCarNo
  C. Backend 历史轨迹页接口（/manager/cartrackinfo/listByCarByTime）：车牌 1d/7d/30d/90d、无车牌、深分页
  D. SQL 层 EXPLAIN (ANALYZE, BUFFERS) 佐证
用法：
  OUT_DIR=<证据目录> python3 deploy/repro/92_trail_200m_bench.py [--skip-cold] [--refresh-samples]
结果写 OUT/perf-trail-200m.json 与 OUT/logs/perf-trail-200m.log。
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

OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261227-opt2-200m-trail-perf/run')
os.environ['OUT_DIR'] = OUT
m.OUT = OUT
T0, T1 = m.T0, m.T1
W7_0, W7_1 = m.W7_0, m.W7_1
W30_0, W30_1 = m.W30_0, m.W30_1
D0, D1 = m.D0, m.D1
PG = m.PG
LOG = []


def log(msg):
    line = f"[{time.strftime('%H:%M:%S')}] {msg}"
    print(line, flush=True)
    LOG.append(line)


def save(res):
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, 'perf-trail-200m.json'), 'w', encoding='utf-8') as f:
        json.dump(res, f, ensure_ascii=False, indent=2)
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    with open(os.path.join(OUT, 'logs', 'perf-trail-200m.log'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(LOG) + '\n')


def discover_samples(cur):
    cache_path = os.path.join(OUT, 'discover-trail-cache.json')
    if os.path.exists(cache_path) and '--refresh-samples' not in sys.argv:
        cached = json.load(open(cache_path, encoding='utf-8'))
        log(f"从缓存加载样本: {cache_path}")
        return cached

    log('=== S. 数据画像与样本自动发现 ===')
    t = time.time()
    cur.execute("select count(*), min(extime), max(extime) from jl_data01.zdata_trail_fitting")
    c, mn, mx = cur.fetchone()
    counts = {'trail': c}
    ranges = {'trail': [str(mn), str(mx)]}
    log(f'  trail: count={c} range={ranges["trail"]} ({time.time()-t:.1f}s)')

    # 热门车牌：取一个 2 小时窗口分组取 top（避免全表 GROUP BY）
    cur.execute("""
        select plate, count(*) from jl_data01.zdata_trail_fitting
        where extime >= '2025-11-15 08:00:00' and extime < '2025-11-15 10:00:00'
        group by plate order by 2 desc limit 5""")
    top = cur.fetchall()
    hot_plate = top[0][0]
    log(f'  2h 窗口热门车牌 top5: {top}')

    # 该热门车牌 90d 实际趟数（走 (plate, extime) 索引）
    cur.execute("""select count(*) from jl_data01.zdata_trail_fitting
                   where plate=%s and extime >= %s and extime <= %s""", (hot_plate, T0, T1))
    hot_cnt = cur.fetchone()[0]
    log(f'  热门车牌 {hot_plate} 90d={hot_cnt}')

    # 样本 cid / big_id / 站点 / 车型：取 10-15 当天一行
    cur.execute("""select encode(cid,'hex'), big_id, en_station_id, ex_station_id,
                          en_vehicle_class, en_vehicle_type
                   from jl_data01.zdata_trail_fitting
                   where extime >= '2025-10-15 10:00:00' and extime < '2025-10-15 11:00:00'
                   limit 1""")
    cid_hex, big_id, en_st, ex_st, vclass, vtype = cur.fetchone()
    cur.execute("select toll_code, toll_name from jl_data01.dim_toll where toll_id=%s", (en_st,))
    en_code, en_name = cur.fetchone()
    cur.execute("select toll_code, toll_name from jl_data01.dim_toll where toll_id=%s", (ex_st,))
    ex_code, ex_name = cur.fetchone()
    log(f'  样本 cid={cid_hex} big_id={big_id} 入口站={en_code}/{en_name} 出口站={ex_code}/{ex_name} '
        f'车型={vclass} 车种={vtype}')

    # 该车牌+入口站 90d 命中（多条件选择性）
    cur.execute("""select count(*) from jl_data01.zdata_trail_fitting
                   where plate=%s and en_station_id=%s and extime >= %s and extime <= %s""",
                (hot_plate, en_st, T0, T1))
    combo_cnt = cur.fetchone()[0]
    log(f'  多条件 车牌+入口站 90d={combo_cnt}')

    samples = {
        'trail_hot_plate': hot_plate, 'trail_hot_plate_90d_count': hot_cnt,
        'trail_plate': hot_plate,
        'trail_sample_cid': cid_hex, 'trail_sample_big_id': str(big_id),
        'en_station_id': en_st, 'ex_station_id': ex_st,
        'entoll_code': en_code, 'entoll_name': en_name,
        'extoll_code': ex_code, 'extoll_name': ex_name,
        'en_vehicle_class': vclass, 'en_vehicle_type': vtype,
        'plate_entoll_90d_count': combo_cnt,
    }
    out = {'counts': counts, 'ranges': ranges, 'samples': samples}
    json.dump(out, open(cache_path, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
    log(f'  samples: {json.dumps(samples, ensure_ascii=False)}')
    return out



def _explain_cases(s, plate, short):
    return [
        ('trail_plate_time_90d_limit10',
         f"""SELECT t.big_id FROM jl_data01.zdata_trail_fitting t
             WHERE t.plate = '{plate}' AND t.extime >= '{T0}' AND t.extime <= '{T1}'
             ORDER BY t.extime DESC LIMIT 10"""),
        ('trail_plate_time_90d_count',
         f"""SELECT count(0) FROM jl_data01.zdata_trail_fitting t
             WHERE t.plate = '{plate}' AND t.extime >= '{T0}' AND t.extime <= '{T1}'"""),
        ('trail_plate_short_like_7d_count',
         f"""SELECT count(0) FROM jl_data01.zdata_trail_fitting t
             WHERE t.plate LIKE '%{short}%' AND t.extime >= '{W7_0}' AND t.extime <= '{W7_1}'"""),
        ('trail_entoll_7d_limit10',
         f"""SELECT t.big_id FROM jl_data01.zdata_trail_fitting t
             JOIN jl_data01.dim_toll et ON et.toll_id = t.en_station_id
             WHERE et.toll_code = '{s["entoll_code"]}' AND t.extime >= '{W7_0}' AND t.extime <= '{W7_1}'
             ORDER BY t.extime DESC LIMIT 10"""),
        ('trail_time_7d_count',
         f"""SELECT count(0) FROM jl_data01.zdata_trail_fitting t
             WHERE t.extime >= '{W7_0}' AND t.extime <= '{W7_1}'"""),
        ('trail_detail_by_cid',
         f"""SELECT t.big_id FROM jl_data01.zdata_trail_fitting t
             WHERE t.cid = decode('{s['trail_sample_cid']}', 'hex')"""),
        ('trail_detail_by_big_id',
         f"""SELECT t.big_id FROM jl_data01.zdata_trail_fitting t
             WHERE t.big_id = {s['trail_sample_big_id']}"""),
    ]


def main():
    skip_cold = '--skip-cold' in sys.argv
    explain_only = '--explain-only' in sys.argv
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    if explain_only:
        existing = json.load(open(os.path.join(OUT, 'perf-trail-200m.json'), encoding='utf-8'))
        s = existing['samples']
        plate = s['trail_hot_plate']
        short = plate[-3:]
        conn = psycopg.connect(**PG)
        conn.autocommit = True
        cur = conn.cursor()
        cur.execute("SET statement_timeout = '300s'")
        plans = []
        results = existing
        for label, sql in _explain_cases(s, plate, short):
            try:
                plans.append(m.explain_sql(label, sql, cur))
            except Exception as e:
                log(f'[EXPLAIN ERR] {label}: {e}')
                plans.append({'label': label, 'sql': sql, 'error': str(e)})
        results['explain'] = plans
        conn.close()
        save(results)
        return 0
    conn = psycopg.connect(**PG)
    conn.autocommit = True
    cur = conn.cursor()
    cur.execute("SET statement_timeout = '300s'")

    disc = discover_samples(cur)
    s = disc['samples']
    results = {'samples': s, 'counts': disc['counts'], 'ranges': disc['ranges']}

    # ---------- A. API list ----------
    log('=== A. API /base/fitting/list（2 亿行）===')
    plate = s['trail_hot_plate']
    short = plate[-3:]
    api_cases = [
        ('fitting_time_1d', {'pageNum': 1, 'pageSize': 10, 'startTime': D0, 'endTime': D1}, False, 3),
        ('fitting_time_7d', {'pageNum': 1, 'pageSize': 10, 'startTime': W7_0, 'endTime': W7_1}, True, 3),
        ('fitting_time_90d', {'pageNum': 1, 'pageSize': 10, 'startTime': T0, 'endTime': T1}, False, 3),
        ('fitting_plate_1d', {'pageNum': 1, 'pageSize': 10, 'envehicleid': plate, 'startTime': D0, 'endTime': D1}, False, 3),
        ('fitting_plate_7d', {'pageNum': 1, 'pageSize': 10, 'envehicleid': plate, 'startTime': W7_0, 'endTime': W7_1}, False, 3),
        ('fitting_plate_30d', {'pageNum': 1, 'pageSize': 10, 'envehicleid': plate, 'startTime': W30_0, 'endTime': W30_1}, False, 3),
        ('fitting_plate_90d', {'pageNum': 1, 'pageSize': 10, 'envehicleid': plate, 'startTime': T0, 'endTime': T1}, True, 3),
        ('fitting_plate_short_7d', {'pageNum': 1, 'pageSize': 10, 'envehicleid': short, 'startTime': W7_0, 'endTime': W7_1}, False, 3),
        ('fitting_entoll_7d', {'pageNum': 1, 'pageSize': 10, 'entollstationid': s['entoll_code'],
                               'startTime': W7_0, 'endTime': W7_1}, False, 3),
        ('fitting_entoll_90d', {'pageNum': 1, 'pageSize': 10, 'entollstationid': s['entoll_code'],
                                'startTime': T0, 'endTime': T1}, False, 2),
        ('fitting_entoll_extoll_7d', {'pageNum': 1, 'pageSize': 10, 'entollstationid': s['entoll_code'],
                                      'extollstationid': s['extoll_code'],
                                      'startTime': W7_0, 'endTime': W7_1}, False, 3),
        ('fitting_plate_entoll_90d', {'pageNum': 1, 'pageSize': 10, 'envehicleid': plate,
                                      'entollstationid': s['entoll_code'],
                                      'startTime': T0, 'endTime': T1}, False, 3),
        ('fitting_vclass_vtype_7d', {'pageNum': 1, 'pageSize': 10,
                                     'envehicleclass': s['en_vehicle_class'],
                                     'envehicletype': s['en_vehicle_type'],
                                     'startTime': W7_0, 'endTime': W7_1}, False, 3),
        ('fitting_plate_90d_page100', {'pageNum': 100, 'pageSize': 10, 'envehicleid': plate,
                                       'startTime': T0, 'endTime': T1}, False, 3),
    ]
    cases = []
    for name, params, cold, wr in api_cases:
        log(f'[API] {name} cold={cold}')
        rec = m.api_case(name, '/base/fitting/list', params, cold=cold, warm_runs=wr)
        cases.append(rec)
        results['api_list'] = cases
        save(results)

    # ---------- B. 详情与轨迹接口 ----------
    log('=== B. API 详情 / carTrackQueryByCarNo ===')
    for name, path in [('fitting_detail_by_cid', '/base/fitting/' + s['trail_sample_cid']),
                       ('fitting_detail_by_big_id', '/base/fitting/' + s['trail_sample_big_id'])]:
        rec = {'name': name, 'endpoint': path, 'runs': []}
        for i in range(3):
            st, body, dt = m.api_call(path, {})
            data = body.get('data') if isinstance(body, dict) else None
            rec['runs'].append({'http': st, 'seconds': round(dt, 3),
                                'has_data': isinstance(data, dict) and bool(data)})
            log(f'  [{name}] run{i+1}: http={st} {dt:.3f}s has_data={rec["runs"][-1]["has_data"]}')
        ts = [r['seconds'] for r in rec['runs'] if r['http'] == 200]
        if ts:
            rec['median_seconds'] = round(statistics.median(ts), 3)
        cases.append(rec)

    for name, t0, t1, cold, wr in [
        ('trackByCarNo_plate_1d', D0, D1, False, 3),
        ('trackByCarNo_plate_7d', W7_0, W7_1, False, 3),
        ('trackByCarNo_plate_30d', W30_0, W30_1, False, 3),
        ('trackByCarNo_plate_90d', T0, T1, False, 3),
    ]:
        log(f'[API] {name}')
        rec = m.api_case(name, '/base/sysutil/carTrackQueryByCarNo',
                         {'pageNum': 1, 'pageSize': 10, 'carNo': plate, 'applyTime1': t0, 'applyTime2': t1},
                         cold=cold, warm_runs=wr)
        cases.append(rec)
    results['api_list'] = cases
    save(results)

    # ---------- C. Backend 历史轨迹页 ----------
    log('=== C. Backend /manager/cartrackinfo/listByCarByTime ===')
    token = m.login()
    bcases = []
    bcases_def = [
        ('backend_trail_plate_1d', {'carNo': plate, 'plateKey': plate, 'applyTime1': D0, 'applyTime2': D1,
                                    'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_7d', {'carNo': plate, 'plateKey': plate, 'applyTime1': W7_0, 'applyTime2': W7_1,
                                    'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_30d', {'carNo': plate, 'plateKey': plate, 'applyTime1': W30_0, 'applyTime2': W30_1,
                                     'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_90d', {'carNo': plate, 'plateKey': plate, 'applyTime1': T0, 'applyTime2': T1,
                                     'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_no_time', {'carNo': plate, 'plateKey': plate, 'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_empty', {'carNo': '', 'plateKey': '', 'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_90d_page2', {'carNo': plate, 'plateKey': plate, 'applyTime1': T0, 'applyTime2': T1,
                                           'pageNum': 2, 'pageSize': 10}),
    ]
    for name, params in bcases_def:
        times = []
        last = {}
        for i in range(3):
            st, body, dt = m.backend_call('GET', '/manager/cartrackinfo/listByCarByTime', token, params=params)
            total = body.get('total') if isinstance(body, dict) else None
            rows = len(body.get('rows') or []) if isinstance(body, dict) else None
            code = body.get('code') if isinstance(body, dict) else None
            times.append(round(dt, 3))
            last = {'http': st, 'total': total, 'rows': rows, 'code': code}
            log(f'  {name} run{i+1}: http={st} code={code} {dt:.3f}s total={total} rows={rows}')
            if st != 200 or (isinstance(body, dict) and code != 200):
                last['error'] = str(body)[:250]
                log(f'     body={str(body)[:250]}')
                break
        bcases.append({'name': name, 'endpoint': '/manager/cartrackinfo/listByCarByTime', 'params': params,
                       'runs': times, 'median_seconds': round(statistics.median(times), 3) if times else None,
                       **last})
    results['backend_lists'] = bcases
    save(results)

    # ---------- D. EXPLAIN ----------
    log('=== D. PG EXPLAIN (ANALYZE, BUFFERS) ===')
    # 冷缓存用例内部重启过 PG，原连接已被终止，这里重新建立连接再跑 EXPLAIN
    conn = psycopg.connect(**PG)
    conn.autocommit = True
    cur = conn.cursor()
    cur.execute("SET statement_timeout = '300s'")
    plans = []
    explain_list = _explain_cases(s, plate, short)
    for label, sql in explain_list:
        try:
            plans.append(m.explain_sql(label, sql, cur))
        except Exception as e:
            log(f'[EXPLAIN ERR] {label}: {e}')
            plans.append({'label': label, 'sql': sql, 'error': str(e)})
        results['explain'] = plans
        save(results)

    conn.close()
    save(results)
    log(f'DONE -> {OUT}/perf-trail-200m.json')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

#!/usr/bin/env python3
"""用正常 UI 分页 pageSize=10 干净复测 Backend 列表与历史轨迹端到端接口（熔断安全版）。

背景：
  1. 66_perf_25m_bench.py 的 D 组误继承了 B 组导出用的 pageSize=10000，触发参数校验 400。
  2. 70 首版在后端 5s 读超时累计达到 5 次后触发熔断器 CIRCUIT_OPEN（30s），后续请求被快速失败污染。
本版将时间窗宽查询放在最后、遇到 CIRCUIT_OPEN 等待 31s 熔断恢复后重测，保证样本干净且如实记录熔断事件次数。

结果写入 perf-results.json['backend_lists_ps10']（覆盖首版被污染数据），首版原始日志见 logs/70-backend-lists-circuit-storm.log。
"""
import json
import os
import statistics
import time

from importlib.util import spec_from_file_location, module_from_spec

HERE = os.path.dirname(os.path.abspath(__file__))
spec = spec_from_file_location('bench66', os.path.join(HERE, '66_perf_25m_bench.py'))
m = module_from_spec(spec)
spec.loader.exec_module(m)


def main():
    res_path = os.path.join(m.OUT, 'perf-results.json')
    results = json.load(open(res_path, encoding='utf-8'))
    s = results['samples']
    G_TYP = s['typical_gantry']['gantry_code']
    SEC_TYP = s['typical_gantry']['section_code']
    PLATE = s['plate']

    token = m.login()
    snap_base = {'pageNum': 1, 'pageSize': 10, 'applyTime1': m.T0, 'applyTime2': m.T1}
    fee_base = {'pageNum': 1, 'pageSize': 10, 'inApplyTime1': m.T0, 'inApplyTime2': m.T1}
    snap_w7 = {**snap_base, 'applyTime1': m.W7_0, 'applyTime2': m.W7_1}
    fee_w7 = {**fee_base, 'inApplyTime1': m.W7_0, 'inApplyTime2': m.W7_1}

    bcases = []
    for name, path, params in [
        ('backend_snapshot_list_plate_90d', '/base/snapshotflow/list',
         {**snap_base, 'platenumber': PLATE}),
        ('backend_snapshot_list_typ_gantry_90d', '/base/snapshotflow/list',
         {**snap_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('backend_fee_list_plate_90d', '/base/feerecords/list',
         {**fee_base, 'vehicleplate': PLATE}),
        ('backend_fee_list_typ_gantry_90d', '/base/feerecords/list',
         {**fee_base, 'sectionCodeStr': SEC_TYP, 'code': G_TYP}),
        ('backend_trail_plate_1d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_plate'], 'plateKey': s['trail_plate'],
          'applyTime1': m.D0, 'applyTime2': m.D1, 'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_7d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_plate'], 'plateKey': s['trail_plate'],
          'applyTime1': m.W7_0, 'applyTime2': m.W7_1, 'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_90d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_plate'], 'plateKey': s['trail_plate'],
          'applyTime1': m.T0, 'applyTime2': m.T1, 'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_plate_no_time', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_plate'], 'plateKey': s['trail_plate'], 'pageNum': 1, 'pageSize': 10}),
        ('backend_trail_hot_plate_90d', '/manager/cartrackinfo/listByCarByTime',
         {'carNo': s['trail_hot_plate'], 'plateKey': s['trail_hot_plate'],
          'applyTime1': m.T0, 'applyTime2': m.T1, 'pageNum': 1, 'pageSize': 10}),
        # 以下宽时间查询在冷/半冷缓存下可能超过 Backend 5s 读超时，放在最后避免拖垮其它用例
        ('backend_snapshot_list_time_7d', '/base/snapshotflow/list', dict(snap_w7)),
        ('backend_fee_list_time_7d', '/base/feerecords/list', dict(fee_w7)),
    ]:
        runs = []
        circuit_events = 0
        attempts = 0
        while len(runs) < 3 and attempts < 12:
            attempts += 1
            st, body, dt = m.backend_call('GET', path, token, params=params)
            code = body.get('code') if isinstance(body, dict) else None
            msg = (body.get('msg') if isinstance(body, dict) else str(body)) or ''
            if 'CIRCUIT_OPEN' in msg:
                circuit_events += 1
                m.log(f"  [ps10] {name} 遇到 CIRCUIT_OPEN，sleep 31s 等待半开恢复后重试...")
                time.sleep(31)
                continue
            total = body.get('total') if isinstance(body, dict) else None
            rows = len(body.get('rows') or []) if isinstance(body, dict) else 0
            r = {'http': st, 'code': code, 'seconds': round(dt, 3), 'total': total, 'rows': rows}
            if code != 200:
                r['msg'] = msg[:200]
            if rows and isinstance(body['rows'][0], dict):
                r0 = body['rows'][0]
                if 'raodTrailList' in r0 or 'trailList' in r0:
                    r['raodTrailList_len'] = len(r0.get('raodTrailList') or [])
                    r['trailList_len'] = len(r0.get('trailList') or [])
            runs.append(r)
            m.log(f"  [ps10] {name} run{len(runs)}: http={st} code={code} {dt:.3f}s total={total} rows={rows}"
                  + (f" msg={r.get('msg')}" if r.get('msg') else ''))
        ok_times = [r['seconds'] for r in runs if r['http'] == 200 and r['code'] == 200]
        bcases.append({'name': name, 'endpoint': path, 'params': params, 'all_runs': runs,
                       'circuit_open_events': circuit_events,
                       'warm_median_seconds': round(statistics.median(ok_times[1:]), 3) if len(ok_times) > 1 else None,
                       'all_ok_count': len(ok_times)})
        # 用例间留 2s 缓冲，避免前一个超时遗留的 PG 查询立刻叠加
        time.sleep(2)

    results['backend_lists_ps10'] = bcases
    with open(res_path, 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=2)
    m.log('DONE -> perf-results.json.backend_lists_ps10（熔断安全版）')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

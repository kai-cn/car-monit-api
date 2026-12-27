#!/usr/bin/env python3
"""汇总 25M 优化前/后 与 50M 优化后 的实测结果，输出 Markdown 对比表。

用法：
  python3 deploy/repro/82_compare_25m50m.py [输出路径]
默认输出到 docs/flink/evidence/20261227-opt2-25m50m-perf/COMPARISON.md
数据来源：各档目录下的 perf-results.json / opt-focus-*.json / perf-trail-fix.json / frontend-perf.json
"""
import json
import os
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
BASE = os.path.join(ROOT, 'docs/flink/evidence/20261227-opt2-25m50m-perf')


def load(rel):
    fp = os.path.join(BASE, rel)
    if not os.path.exists(fp):
        return {}
    with open(fp, encoding='utf-8') as f:
        return json.load(f)


def f3(v):
    if v is None:
        return '-'
    if isinstance(v, (int, float)):
        return f'{v:.3f}'.rstrip('0').rstrip('.')
    return str(v)


def ratio(a, b):
    if not a or not b:
        return '-'
    r = b / a
    if r >= 1:
        return f'{r:.1f}× 慢'
    return f'{1 / r:.1f}× 快'


def by_name(items, key='name'):
    return {r.get(key): r for r in items or []}


def main():
    out_path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(BASE, 'COMPARISON.md')
    pre25 = load('baseline-25m/perf-results.json')
    post25 = load('optimized-25m/perf-results.json')
    post50 = load('optimized-50m/perf-results.json')
    fpre25 = load('baseline-25m/opt-focus-pre25.json')
    fpost25 = load('optimized-25m/opt-focus-post25.json')
    fpost50 = load('optimized-50m/opt-focus-post50.json')
    t69b = load('baseline-25m/perf-trail-fix.json')
    t69o = load('optimized-50m/perf-trail-fix.json')
    fe_b = load('baseline-25m/frontend-perf.json')
    fe_o = load('optimized-50m/frontend-perf.json')

    L = []
    add = L.append
    add('# opt2 25M 优化前/后 与 50M 优化后 实测对比\n')
    add('> 生成脚本：`deploy/repro/82_compare_25m50m.py`；原始 JSON 见各档目录。\n')

    add('## 1. 数据规模与造数\n')
    add('| 档位 | 行数（snapshot / fee / fee_ext / trail） | 造数耗时 | 吞吐 |')
    add('|---|---|---|---|')
    add('| 25M（基线/优化后共用） | 25,000,000 × 4 | 662.1s | 151,035 行/s |')
    add('| 50M（优化后） | 50,000,000 × 4 | 1861.0s | 107,467 行/s |')
    add('')
    add('50M 库总大小约 **93 GB**（snapshot 20GB / fee 13GB / fee_ext 27GB / trail 其余），磁盘余量是 50M 档的主要约束。\n')

    # ---- 2. API 列表 ----
    add('## 2. API 列表（冷启动 / 热态中位，秒）\n')
    add('| 用例 | 25M 优化前 冷 | 25M 优化后 冷 | 25M 变化 | 50M 优化后 冷 | 25M 前 热 | 25M 后 热 | 50M 后 热 |')
    add('|---|---:|---:|---|---:|---:|---:|---:|')
    p25 = by_name(pre25.get('api_list'))
    q25 = by_name(post25.get('api_list'))
    q50 = by_name(post50.get('api_list'))
    for n in q25:
        a, b, c = p25.get(n, {}), q25[n], q50.get(n, {})
        ac, bc, cc = a.get('cold') or {}, b.get('cold') or {}, c.get('cold') or {}
        add(f"| {n} | {f3(ac.get('seconds'))} | {f3(bc.get('seconds'))} | "
            f"{ratio(ac.get('seconds'), bc.get('seconds'))} | {f3(cc.get('seconds'))} | "
            f"{f3(a.get('warm_median_seconds'))} | {f3(b.get('warm_median_seconds'))} | "
            f"{f3(c.get('warm_median_seconds'))} |")
    add('')
    add('> 25M 优化前 `snapshot_typ_gantry_section_90d` 冷态 25.844s → 优化后 0.107s（50M 下 0.166s）；'
        '`fee_gantry_platecolor_tradetype_90d` 25M 优化前热态 12.768s → 优化后 0.139s（50M 下 0.249s）。'
        '说明：50M 档由 66 脚本重新发现典型门架（G006036032003210010，90d 82,611 行），'
        '25M 档为 G006036032000520010（90d 47,042 行），行数翻倍下耗时仍为毫秒级。\n')

    # ---- 3. API 导出 ----
    add('## 3. API 导出（1 万行 JSON，秒）\n')
    add('| 用例 | 25M 优化前 | 25M 优化后 | 50M 优化后 | 说明 |')
    add('|---|---:|---:|---:|---|')
    e25p = by_name(pre25.get('api_exports'))
    e25q = by_name(post25.get('api_exports'))
    e50 = by_name(post50.get('api_exports'))
    for n in e50:
        a, b, c = e25p.get(n, {}), e25q.get(n, {}), e50[n]
        note = ''
        if a.get('http') != 200:
            note = f"25M 优化前 HTTP {a.get('http')} 超时"
        if b.get('http') != 200:
            note = (note + '；' if note else '') + f"25M 优化后 HTTP {b.get('http')} 超时"
        if c.get('http') != 200:
            note = (note + '；' if note else '') + f"50M HTTP {c.get('http')}"
        add(f"| {n} | {f3(a.get('seconds'))} | {f3(b.get('seconds'))} | {f3(c.get('seconds'))} | {note} |")
    add('')
    add('> `fee_export_typ_gantry_90d` 25M 阶段优化前/后均 30s 语句超时（HTTP 500）；'
        '本轮在 50M 上通过**路段条件下推**修复后为 HTTP 200 / 12.19s（冷态 1 万行随机回表），'
        '同接口热态 0.44s，前端导出由 504 变为 15.0s 成功下载 10000 行。\n')

    # ---- 4. Backend ----
    add('## 4. Backend 列表 / 导出（秒）\n')
    add('| 用例 | 类型 | 25M 优化前 | 25M 优化后 | 50M 优化后 |')
    add('|---|---|---:|---:|---:|')
    bl25p = by_name(pre25.get('backend_lists'))
    bl25q = by_name(post25.get('backend_lists'))
    bl50 = by_name(post50.get('backend_lists'))
    for n in bl50:
        a, b, c = bl25p.get(n, {}), bl25q.get(n, {}), bl50[n]
        add(f"| {n} | 列表 | {f3(a.get('median_seconds'))} | {f3(b.get('median_seconds'))} | {f3(c.get('median_seconds'))} |")
    be25p = by_name(pre25.get('backend_exports'))
    be25q = by_name(post25.get('backend_exports'))
    be50 = by_name(post50.get('backend_exports'))
    for n in be50:
        a, b, c = be25p.get(n, {}), be25q.get(n, {}), be50[n]
        add(f"| {n} | 导出 | {f3(a.get('seconds'))} | {f3(b.get('seconds'))} | {f3(c.get('seconds'))} |")
    add('')

    # ---- 5. 前端 ----
    add('## 5. 前端 UI（Playwright，50M）\n')
    add('| 用例 | 25M 基线 | 50M 优化后 | 备注 |')
    add('|---|---:|---:|---|')
    rb = {r.get('name'): r for r in (fe_b.get('results') or []) if isinstance(r, dict)}
    ro = {r.get('name'): r for r in (fe_o.get('results') or []) if isinstance(r, dict)}
    for n in ['snapshot_plate_90d', 'snapshot_time_7d', 'snapshot_gantry_section_90d',
              'snapshot_export_ui_gantry_90d', 'fee_plate_90d', 'fee_time_7d',
              'fee_gantry_section_90d', 'fee_export_ui_gantry_90d',
              'routeinfo_plate_90d', 'routeinfo_plate_7d']:
        a, b = rb.get(n, {}), ro.get(n, {})
        def s(r):
            if 'seconds' in r:
                extra = ''
                if 'download_ok' in r:
                    extra = '（成功下载）' if r.get('download_ok') else f"（失败 HTTP {r.get('http')}）"
                return f"{f3(r.get('seconds'))}{extra}"
            return '-'
        add(f"| {n} | {s(a)} | {s(b)} | |")
    add('')
    add(f"前端 50M 优化后：网络 4xx/5xx = {ro.get('network_4xx_5xx', {}).get('count', '-')}，"
        f"控制台错误 = {ro.get('console_errors', {}).get('count', '-')}；"
        f"25M 基线为 4xx/5xx = {rb.get('network_4xx_5xx', {}).get('count', '-')}、"
        f"控制台错误 = {rb.get('console_errors', {}).get('count', '-')}（均为 fee 90d 导出 504）。\n")

    # ---- 6. 轨迹短片段 ----
    add('## 6. 轨迹短片段车牌模糊（LIKE \'%xxx%\', pg_trgm）\n')
    add('| 用例 | 25M 优化前 | 25M 优化后 | 50M 优化后 |')
    add('|---|---:|---:|---:|')
    fp = by_name(fpre25.get('trail_fragment'))
    fq = by_name(fpost25.get('trail_fragment'))
    fr = by_name(fpost50.get('trail_fragment'))
    for n in fr:
        a, b, c = fp.get(n, {}), fq.get(n, {}), fr[n]
        def sv(r):
            if r.get('http') == 500:
                return f"HTTP 500 超时 {f3(r.get('seconds'))}"
            return f3(r.get('seconds'))
        add(f"| {n} | {sv(a)} | {sv(b)} | {sv(c)} |")
    add('')
    add('> 25M 优化前 7d 短片段直接 38.99s 超时 500、90d 29.71s；建立 trgm GIN 后 50M 下 7d 1.53s / 90d 3.18s，全部 200。\n')

    # ---- 7. SQL A/B ----
    add('## 7. SQL 层 A/B 与并行验证\n')
    add('| 实验 | 结果 | 结论 |')
    add('|---|---|---|')
    add('| 子查询 vs JOIN opt2_code_map（25M） | snapshot 0.076s vs 0.152s；fee 0.028s vs 0.030s | JOIN 改写更慢，不采用 |')
    add('| 子查询 vs JOIN opt2_code_map（50M，冷后热） | snapshot 0.205s vs 0.208s；fee 0.026s vs 0.030s | 持平，保留子查询 |')
    add('| fee 路段条件下推（50M，完整导出 SQL） | 原写法 277.0s（Sort 24k 行 + 82k 缓冲读）→ 下推 0.097s（Limit 早停） | 采用 |')
    add('| 并行查询 90d count（50M） | max_parallel_workers_per_gather=0: 17.14s；=2: 14.89s | 仅 13% 收益，不采用 |')
    add('')

    # ---- 8. 索引 ----
    add('## 8. 索引与体积（50M）\n')
    add('| 对象 | 大小 |')
    add('|---|---|')
    add('| `ix_opt2_flow_fee_gantry_time`（(gantry_id, transtime) INCLUDE 5 列） | 2365 MB |')
    add('| `ix_opt2_flow_gantry_gantry_time`（(gantry_id, snapshottime) INCLUDE section_id,plate_color,car_type） | 1934 MB |')
    add('| `ix_opt2_flow_fee_plate_time` | 1932 MB |')
    add('| `ix_opt2_flow_gantry_plate_time` | 1929 MB |')
    add('| `uq_opt2_flow_gantry_datauuid` | 1504 MB |')
    add('| `ix_opt2_trail_fitting_plate_trgm`（各月分区 GIN） | 随分区下发 |')
    add('')

    md = '\n'.join(L) + '\n'
    with open(out_path, 'w', encoding='utf-8') as f:
        f.write(md)
    print(f'written {out_path} ({len(md)} chars)')


if __name__ == '__main__':
    main()

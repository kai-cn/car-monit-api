#!/usr/bin/env python3
"""46_opt5_combo_200k.py — 在 42 单因子矩阵全部完成后，追加防抖组合与剂量验证轮次。

复用 42_opt5_200k_matrix.run_one（同口径 25 号压测、同验收门槛、同清理与证据落盘规范），
向 OUT 目录写入 B5/B6 的 _summary.json 与 combo_summary.json / combo_live_table.md。
"""
import importlib.util
import json
import time

P42 = '/workspace/car-monit-api/deploy/repro/opt3/42_opt5_200k_matrix.py'
spec = importlib.util.spec_from_file_location('opt5_m42', P42)
m42 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m42)

COMBO_VARIANTS = [
    ('B5_debounce10s_flush1s', '组合：B4 防抖10s + B2 flush 1000ms（其余同 B0）',
     dict(m42.BASE_FLINK, debounce='10000', flush_ms='1000')),
    ('B6_debounce20s', '剂量：相对 B0 仅加闭合防抖 trail.close.debounce.ms=20000',
     dict(m42.BASE_FLINK, debounce='20000')),
]


def main():
    m42.log(f'================ opt5 追加组合验证 B5/B6 启动 boot_id={m42.boot_id()} ================')
    results = []
    for tag, note, cfg in COMBO_VARIANTS:
        res = m42.run_one(tag, note, cfg, sb_mb=256)
        results.append(res)
        matrix = {
            'tested_at': time.strftime('%F %T%z'), 'boot_id': m42.boot_id(),
            'results': results,
        }
        json.dump(matrix, open(f'{m42.OUT}/combo_summary.json', 'w'), ensure_ascii=False, indent=2)
        m42.write_md_table(results)
        md = open(f'{m42.OUT}/matrix_live_table.md').read()
        open(f'{m42.OUT}/combo_live_table.md', 'w').write(md)
    open(f'{m42.MARK}/combo_complete.flag', 'w').write(time.strftime('%F %T'))
    m42.log('追加组合验证全部完成。')


if __name__ == '__main__':
    main()

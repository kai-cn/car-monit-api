#!/usr/bin/env python3
"""有界阻塞式状态巡检：每 60s 打印一次关键状态；出现阶段跃迁标记或异常时提前返回。"""
import glob
import json
import os
import sys
import time

DUR = int(sys.argv[1]) if len(sys.argv) > 1 else 540
EVID = '/workspace/car-monit-api/docs/flink/evidence/20261230-opt3/logs'
FREEZE = '/workspace/car-monit-api/docs/flink/evidence/20261231-opt3-10m-50m/copy-freeze-50m'
PROD = '/workspace/car-monit-api/docs/flink/evidence/20261231-opt3-10m-50m/prod-restore'
SAMPLES = '/workspace/.local/logs/catchup-10m-samples.jsonl'


def oom():
    for l in open('/sys/fs/cgroup/memory.events'):
        if l.startswith('oom_kill '):
            return int(l.split()[1])
    return -1


def flink_alive():
    for p in os.listdir('/proc'):
        if not p.isdigit():
            continue
        try:
            c = open(f'/proc/{p}/cmdline', 'rb').read()
            if open(f'/proc/{p}/comm').read().strip() == 'java' and b'flink-trail-tools-1.0.0.jar' in c and b'\x00job\x00' in c:
                return True
        except Exception:
            pass
    return False


def proc_alive(needle):
    for p in os.listdir('/proc'):
        if not p.isdigit():
            continue
        try:
            cmd = open(f'/proc/{p}/cmdline', 'rb').read().decode(errors='ignore')
            # 仅匹配 python/bash 直接执行脚本，排除包装命令行
            parts = cmd.split('\x00')
            if len(parts) > 1 and any(needle in a for a in parts[1:3]):
                return True
        except Exception:
            pass
    return False


def last_sample():
    try:
        lines = open(SAMPLES).read().splitlines()[-30:]
        rows = [json.loads(l) for l in lines if l.strip()]
        rows = [r for r in rows if r.get('remaining') is not None]
        return rows
    except Exception:
        return []


def stage_snapshot():
    m = {}
    m['10m_sum'] = os.path.exists(f'{EVID}/20_trail_10m_final_summary.json')
    m['q_done'] = os.path.exists(f'{EVID}/20_trail_10m_quality_done.json')
    m['ld_start'] = os.path.exists(f'{FREEZE}/load_started.flag')
    m['load_ok'] = os.path.exists(f'{FREEZE}/load_summary.json') and json.load(open(f'{FREEZE}/load_summary.json')).get('pass') is True
    m['stageA'] = os.path.exists(f'{FREEZE}/stage_a_chain_done.json')
    m['ab_ok'] = os.path.exists(f'{FREEZE}/ab_bench_done.json')
    m['pg_rest'] = os.path.exists(f'{PROD}/34_restore_result.json')
    m['final'] = os.path.exists(f'{PROD}/final_chain_done.json')
    m['c32_exit'] = open('/workspace/.local/chain32_exit_code').read().strip() if os.path.exists('/workspace/.local/chain32_exit_code') else None
    m['c36_exit'] = open('/workspace/.local/chain36_exit_code').read().strip() if os.path.exists('/workspace/.local/chain36_exit_code') else None
    m['f36_fail'] = os.path.exists(f'{PROD}/final_chain_failed.json')
    return m


t0 = time.time()
initial = stage_snapshot()
it = 0
while True:
    it += 1
    now_s = time.strftime('%F %T')
    rows = last_sample()
    rem_info = 'remaining=?'
    if rows:
        b = rows[-1]
        rem_info = f"remaining={b['remaining'] / 1e6:.3f}M"
        if len(rows) >= 2:
            a = rows[0]
            dt = b['t_s'] - a['t_s']
            if dt > 0:
                rate = (a['remaining'] - b['remaining']) / dt
                eta = b['remaining'] / rate / 60 if rate > 0 else 0
                rem_info += f" rate={rate:.0f}/s eta={eta:.1f}min"
    mem_gb = int(open('/sys/fs/cgroup/memory.current').read()) / 1073741824.0
    st = stage_snapshot()
    extra = ''
    if st['ld_start'] and not st['stageA']:
        # 显示 load 各子阶段日志尾部进展
        ldir = f'{FREEZE}/logs'
        for fn in ('load-fee.log', 'load-snapshot.log', 'load-trail.log', 'index-a-nondeffered.log'):
            p = f'{ldir}/{fn}'
            if os.path.exists(p) and time.time() - os.path.getmtime(p) < 600:
                try:
                    last = [x for x in open(p, errors='ignore').read().splitlines() if x.strip()][-1]
                    extra += f' | {fn}:{last[:100]}'
                except Exception:
                    pass
    print(f'{now_s} flink={flink_alive()} p29={proc_alive("29_catchup_then_topup_10m.py")} '
          f'{rem_info} mem={mem_gb:.2f}G oom={oom()} stage={st}{extra}', flush=True)
    if st != initial:
        print('>>> 阶段标记发生变化，提前返回检查！', flush=True)
        break
    if st['c32_exit'] not in (None, '0') or st['c36_exit'] not in (None, '0') or st['f36_fail']:
        print('>>> 链条非零退出或失败标记，提前返回检查！', flush=True)
        break
    if time.time() - t0 >= DUR:
        break
    time.sleep(60)

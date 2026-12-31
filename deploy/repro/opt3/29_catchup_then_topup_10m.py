#!/usr/bin/env python3
"""守候 Flink 追平 Kafka 既有积压，随后按精确缺口用新 seed 补发轨迹到 10,000,000 条。

阶段：
  1. wait_catchup：轮询 Flink REST 获取 4 个 source 分区 currentOffset 合计，计算相对日志末端剩余积压；
     同时记录 cgroup oom_kill、叶子分区 n_tup_ins，落轻量日志。
  2. settle：剩余积压 <= 阈值后进入沉淀期，等待闭合防抖/空闲定时器完成（n_tup_ins 增量趋稳）。
  3. topup：精确 count(*) 得非 legacy 轨迹行数（扣除 202509/202510/202511 三个 legacy 分区行数），
     按 gap = 10_000_000 - nonlegacy 调用 25_produce_e2e_bench.py 补发（全新 seed 防 cid 碰撞）。
  4. final_verify：补发脚本退出后再精确复核一次行数，写 20_trail_10m_final_summary.json。
"""
import json
import os
import re
import subprocess
import time
import urllib.request

ROOT = '/workspace/car-monit-api'
EVID = f'{ROOT}/docs/flink/evidence/20261230-opt3/logs'
FLINK_LOG = os.environ.get('FLINK_LOG_FILE', '/workspace/.local/logs/flink-job-v21-resume8.log')
WATCH_LOG = '/workspace/.local/logs/catchup-10m-watch.log'
SAMPLES_JSONL = '/workspace/.local/logs/catchup-10m-samples.jsonl'
PG_ENV = dict(os.environ, PGPASSWORD='pg-test-2026')
LEGACY_PARTS = ('zdata_trail_fitting_v3_p202509', 'zdata_trail_fitting_v3_p202510', 'zdata_trail_fitting_v3_p202511')


def log(msg):
    line = time.strftime('%F %T') + ' ' + msg
    with open(WATCH_LOG, 'a') as f:
        f.write(line + '\n')
    print(line, flush=True)


def psql_int(sql):
    out = subprocess.check_output(
        ['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic', '-At', '-c', sql],
        env=PG_ENV, stderr=subprocess.DEVNULL, timeout=300).decode().strip()
    return int(out or 0)


def trail_ins_stat():
    return psql_int("SELECT coalesce(sum(n_tup_ins),0) FROM pg_stat_user_tables "
                    "WHERE schemaname='jl_data01' AND relname LIKE 'zdata_trail_fitting_v3_p%'")


def oom_kill():
    for l in open('/sys/fs/cgroup/memory.events'):
        if l.startswith('oom_kill '):
            return int(l.split()[1])
    return 0


def rest_base():
    path = FLINK_LOG
    ptr = '/workspace/.local/flink_current_log'
    if os.path.exists(ptr):
        cand = open(ptr).read().strip()
        if cand and os.path.exists(cand):
            path = cand
    txt = open(path, errors='ignore').read()
    ports = re.findall(r'Rest endpoint listening at localhost:(\d+)', txt)
    return f'http://127.0.0.1:{ports[-1]}' if ports else None


def kafka_end_sum():
    out = subprocess.check_output(
        ['docker', 'exec', 'cmt-kafka', '/opt/kafka/bin/kafka-get-offsets.sh',
         '--bootstrap-server', '127.0.0.1:9092', '--topic', 'device-raw-data'],
        text=True, timeout=30, stderr=subprocess.DEVNULL)
    return sum(int(line.strip().split(':')[2]) for line in out.splitlines()
               if line.strip().startswith('device-raw-data:'))


def kafka_positions(end_sum_val):
    """返回 (currentOffset_sum, logEndOffset_sum)；通过 Flink REST 按 subtask 读取 currentOffset。"""
    base = rest_base()
    if not base:
        return None, None
    jobs = json.loads(urllib.request.urlopen(base + '/jobs', timeout=10).read())['jobs']
    running = [j for j in jobs if (j.get('status') or j.get('state')) == 'RUNNING']
    jid = (running[0] if running else jobs[0])['id']
    jd = json.loads(urllib.request.urlopen(f'{base}/jobs/{jid}', timeout=10).read())
    vid = next(v['id'] for v in jd['vertices'] if v['name'].startswith('Source: kafka-raw-source'))
    pos = {}
    for i in range(4):
        mm = json.loads(urllib.request.urlopen(f'{base}/jobs/{jid}/vertices/{vid}/subtasks/{i}/metrics', timeout=10).read())
        for x in mm:
            if x['id'].endswith('.currentOffset') and 'partition.' in x['id']:
                part = x['id'].split('partition.')[1].split('.')[0]
                r = json.loads(urllib.request.urlopen(
                    f"{base}/jobs/{jid}/vertices/{vid}/subtasks/{i}/metrics?get={x['id']}", timeout=10).read())
                for y in r:
                    if y.get('value') is not None:
                        pos[part] = float(y['value'])
    if len(pos) < 4:
        return None, None
    return sum(pos.values()), end_sum_val


def exact_nonlegacy_count():
    legacy = sum(psql_int(f'SELECT count(*) FROM jl_data01.{t}') for t in LEGACY_PARTS)
    total = psql_int('SELECT count(*) FROM jl_data01.zdata_trail_fitting')
    return total, legacy, total - legacy


def main():
    t0 = time.time()
    end_sum_fixed = kafka_end_sum()
    log(f'开始守候积压追平（日志 {FLINK_LOG} 定位 Flink REST，实测 Kafka 末端位点合计 end_sum={end_sum_fixed:.0f}）')
    last_ins = None
    stable_cnt = 0
    near_cnt = 0
    last_pos_sum = None
    while time.time() - t0 < 6 * 3600:
        ok = oom_kill()
        if ok > 0:
            log(f'FATAL: oom_kill={ok} > 0，终止守候脚本')
            return
        try:
            pos_sum, end_sum = kafka_positions(end_sum_fixed)
        except Exception as e:
            pos_sum, end_sum = None, None
            log(f'读取 Kafka position 指标异常（重试中）: {type(e).__name__}: {e}')
        ins = trail_ins_stat()
        remaining = (end_sum - pos_sum) if (pos_sum is not None and end_sum is not None) else None
        rec = {'t_s': round(time.time() - t0, 1), 'pos_sum': pos_sum, 'end_sum': end_sum,
               'remaining': remaining, 'trail_n_tup_ins': ins, 'oom_kill': ok}
        with open(SAMPLES_JSONL, 'a') as f:
            f.write(json.dumps(rec) + '\n')
        log(f'catchup t={rec["t_s"]:.0f}s remaining={remaining} pos_sum={pos_sum} trail_ins={ins}')
        if remaining is not None and remaining <= 200000:
            near_cnt += 1
        else:
            near_cnt = 0
        if last_pos_sum is not None and pos_sum is not None and abs(pos_sum - last_pos_sum) < 50000:
            stable_cnt += 1
        else:
            stable_cnt = 0
        last_ins = ins
        last_pos_sum = pos_sum
        if near_cnt >= 2 or stable_cnt >= 6:
            log(f'满足追平条件 near_cnt={near_cnt} stable_cnt={stable_cnt}，进入沉淀期')
            break
        time.sleep(30)

    # 沉淀：等待最多 15 分钟，直到连续 3 个 30s 间隔 n_tup_ins 增量很小
    t_set = time.time()
    quiet = 0
    while time.time() - t_set < 900:
        a = trail_ins_stat()
        time.sleep(30)
        b = trail_ins_stat()
        d = b - a
        log(f'settle t={time.time()-t_set:.0f}s trail_ins_delta_30s={d}')
        quiet = quiet + 1 if d < 500 else 0
        if quiet >= 3:
            break

    total, legacy, nonlegacy = exact_nonlegacy_count()
    log(f'追平后精确计数: total={total}, legacy={legacy}, nonlegacy={nonlegacy}')
    gap = max(0, 10000000 - nonlegacy)

    topup_proc_rc = None
    if gap > 0:
        out_json = f'{EVID}/19_produce_10m_topup.json'
        env = dict(os.environ,
                   P_RATE='2500', P_TRIPS=str(gap), P_DURATION='86400', P_SEED='20261277',
                   P_SAMPLE_S='15', P_ODS_EVERY='0', P_ANCHOR_FAST='1', P_GROUP='flink-trail-opt3-v21-10m',
                   P_PROD_HEAP='768m', P_POOL='500000', P_MAX_ACTIVE='800000', P_DRAIN_S='150',
                   P_CATCHUP_MAX_S='7200', P_OUT=out_json)
        bench_stdout = '/workspace/.local/logs/topup-10m-bench.out'
        log(f'启动补发 producer: gap={gap} 趟（新 seed=20261277），输出 {out_json}')
        with open(bench_stdout, 'w') as bs:
            p = subprocess.Popen(['python3', f'{ROOT}/deploy/repro/opt3/25_produce_e2e_bench.py'],
                                 env=env, cwd=ROOT, stdout=bs, stderr=subprocess.STDOUT)
            topup_proc_rc = p.wait()
        log(f'补发脚本退出 rc={topup_proc_rc}，等待 90s 让残余防抖/延迟队列收尾')
        time.sleep(90)

    total2, legacy2, nonlegacy2 = exact_nonlegacy_count()
    summary = {
        'finished_at': time.strftime('%F %T'),
        'pre_topup_exact': {'total': total, 'legacy': legacy, 'nonlegacy': nonlegacy, 'gap_to_10m': gap},
        'topup_rc': topup_proc_rc,
        'final_exact': {'total': total2, 'legacy': legacy2, 'nonlegacy': nonlegacy2,
                        'delta_vs_10m': nonlegacy2 - 10000000},
        'oom_kill': oom_kill(),
    }
    out_sum = f'{EVID}/20_trail_10m_final_summary.json'
    with open(out_sum, 'w') as f:
        json.dump(summary, f, ensure_ascii=False, indent=2)
    log('最终精确结果: ' + json.dumps(summary, ensure_ascii=False))


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""守候 29_catchup_then_topup_10m.py 完成（20_trail_done 标记），随后对 1000 万轨迹做质量抽检并停 Flink。

产出：
  EVID/19_trail_10m_quality.json          TrailQualityVerifier 抽检结果（默认 30000 行）
  EVID/20_trail_10m_quality_done.json     完成标记（防重复运行）与执行摘要
"""
import json
import os
import subprocess
import time

ROOT = '/workspace/car-monit-api'
EVID = f'{ROOT}/docs/flink/evidence/20261230-opt3/logs'
SUMMARY_PATH = f'{EVID}/20_trail_10m_final_summary.json'
DONE_PATH = f'{EVID}/20_trail_10m_quality_done.json'
QUALITY_OUT = f'{EVID}/19_trail_10m_quality.json'
LOG = '/workspace/.local/logs/quality-10m.log'


def log(msg):
    line = time.strftime('%F %T') + ' ' + msg
    with open(LOG, 'a', encoding='utf-8') as f:
        f.write(line + '\n')
    print(line, flush=True)


def main():
    if os.path.exists(DONE_PATH):
        log('done 标记已存在，直接退出')
        return
    log('守候 20_trail_10m_final_summary.json ...')
    while not os.path.exists(SUMMARY_PATH):
        time.sleep(30)
    # 确保 25_produce_bench / simulator produce 进程已退出
    for _ in range(60):
        out = subprocess.run(['ps', '-eo', 'args'], capture_output=True, text=True).stdout
        alive = [l for l in out.splitlines()
                 if ('--mode=produce' in l and 'python3' not in l)
                 or '25_produce_e2e_bench.py' in l]
        # 排除 grep 自身与本 python
        alive = [l for l in alive if '31_post_10m_quality' not in l and 'ps -eo' not in l]
        if not alive:
            break
        time.sleep(5)
    log('10M 汇总文件已生成且 producer 退出，静置 20s 后停止 Flink 并跑质量抽检')

    # 先停 Flink，避免抽检 SQL 与 Flink 争用 4 核 CPU
    subprocess.run(['pkill', '-f', 'flink-trail-tools-1.0.0.jar job'], check=False)
    time.sleep(10)

    t0 = time.time()
    cmd = [
        '/usr/lib/jvm/java-21-openjdk-amd64/bin/java',
        '-cp', f'{ROOT}/car-monit-flink/flink-trail-tools/target/flink-trail-tools-1.0.0.jar',
        f'{ROOT}/deploy/repro/opt3/TrailQualityVerifier.java',
        QUALITY_OUT, '30000',
    ]
    with open('/workspace/.local/logs/quality-10m-java.log', 'w', encoding='utf-8') as jf:
        rc = subprocess.run(cmd, cwd=ROOT, stdout=jf, stderr=subprocess.STDOUT, timeout=1800).returncode
    dt = round(time.time() - t0, 1)
    summary = {}
    if os.path.exists(QUALITY_OUT):
        try:
            summary = json.load(open(QUALITY_OUT, encoding='utf-8'))
        except Exception as e:
            log(f'解析 quality JSON 异常: {e}')
    done = {
        'finished_at': time.strftime('%F %T'),
        'verifier_rc': rc,
        'elapsed_s': dt,
        'sampled_rows': (summary.get('binary_sample') or {}).get('sampled_rows'),
        'quality_path': QUALITY_OUT,
    }
    json.dump(done, open(DONE_PATH, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
    log(f'10M 质量抽检完成: {json.dumps(done, ensure_ascii=False)}')


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""opt3 全链路自愈 watchdog：由 supervisord 托管，沙箱 VM 冻结重启后自动恢复容器、Flink checkpoint 与下游链。"""
import fcntl
import glob
import json
import os
import signal
import subprocess
import time

LOCK_F = '/tmp/opt3_watchdog.lock'
ROOT = '/workspace/car-monit-api'
EVID = f'{ROOT}/docs/flink/evidence/20261230-opt3/logs'
FREEZE_OUT = f'{ROOT}/docs/flink/evidence/20261231-opt3-10m-50m/copy-freeze-50m'
PROD_DIR = f'{ROOT}/docs/flink/evidence/20261231-opt3-10m-50m/prod-restore'
SUMMARY = f'{EVID}/20_trail_10m_final_summary.json'
Q_DONE = f'{EVID}/20_trail_10m_quality_done.json'
STAGE_A_DONE = f'{FREEZE_OUT}/stage_a_chain_done.json'
FINAL_DONE = f'{PROD_DIR}/final_chain_done.json'
STATE_F = '/workspace/.local/watchdog_state.json'
LOG_F = '/workspace/.local/logs/watchdog.log'

PG_ENV = dict(os.environ, PGPASSWORD='pg-test-2026')
os.makedirs('/workspace/.local/logs', exist_ok=True)


def log(msg):
    line = time.strftime('%F %T') + ' [watchdog] ' + msg
    try:
        with open(LOG_F, 'a') as f:
            f.write(line + '\n')
    except Exception:
        pass


def sh(cmd, timeout=30, env=None):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)


def proc_running(needle):
    for p in os.listdir('/proc'):
        if not p.isdigit():
            continue
        try:
            with open(f'/proc/{p}/cmdline', 'rb') as f:
                cmd = f.read().decode(errors='ignore')
        except Exception:
            continue
        if needle in cmd:
            # 排除 bash -c 包装里包含 needle 的自身命令（本脚本名不含各业务脚本名，安全）
            return True
    return False


def flink_job_running():
    for p in os.listdir('/proc'):
        if not p.isdigit():
            continue
        try:
            c = open(f'/proc/{p}/cmdline', 'rb').read()
            comm = open(f'/proc/{p}/comm').read().strip()
            if comm == 'java' and b'flink-trail-tools-1.0.0.jar' in c and b'\x00job\x00' in c:
                return True
        except Exception:
            continue
    return False


def load_state():
    try:
        return json.load(open(STATE_F))
    except Exception:
        return {}


def save_state(st):
    json.dump(st, open(STATE_F, 'w'))


def pg_psql(sql, timeout=60):
    r = sh(['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic', '-At', '-c', sql], timeout=timeout, env=PG_ENV)
    return r.returncode, r.stdout.strip()


def latest_ckpt():
    best = None
    best_mt = 0
    now = time.time()
    for d in glob.glob('/workspace/.local/flink-ckpt/*/chk-*'):
        meta = os.path.join(d, '_metadata')
        if os.path.isfile(meta):
            mt = os.path.getmtime(meta)
            if now - mt > 20 and mt > best_mt:
                best, best_mt = d, mt
    return best


def start_detached(argv, env=None, log_path=None, append=True):
    f = open(log_path, 'ab' if append else 'wb') if log_path else open('/dev/null', 'ab')
    p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT,
                         start_new_session=True, cwd=ROOT, env=env)
    return p.pid


def main():
    fd = os.open(LOCK_F, os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        log('已有 watchdog 实例运行，退出')
        return

    log('watchdog 启动')
    st = load_state()
    while True:
        try:
            tick(st)
        except Exception as e:
            log(f'tick 异常: {type(e).__name__}: {e}')
        save_state(st)
        time.sleep(15)


def tick(st):
    # 1. 基础设施容器自启
    ps_out = sh(['docker', 'ps', '--format', '{{.Names}}'], timeout=20).stdout.splitlines()
    need = ['cmt-pg18', 'cmt-kafka', 'redis-single']
    if os.path.exists(f'{PROD_DIR}/34_restore_result.json'):
        need.append('cmt-es')
    for c in need:
        if c not in ps_out:
            r = sh(['docker', 'start', c], timeout=40)
            log(f'容器 {c} 未运行，执行 docker start rc={r.returncode} {r.stdout.strip()[:80]}')

    # 2. PG 就绪后处理 checkpoint 与 Flink
    if sh(['pg_isready', '-h', '127.0.0.1', '-p', '5433'], timeout=10).returncode == 0:
        rc, wl = pg_psql('show wal_level', timeout=15)
        if rc != 0:
            return
        summary_ok = os.path.exists(SUMMARY)
        if summary_ok:
            for fl in ('/workspace/.local/auto_flink.enable', '/workspace/.local/pg_fast_ckpt.enable'):
                if os.path.exists(fl):
                    os.remove(fl)
                    log(f'10M 汇总已生成，移除标记 {fl}')

        # 2a. 周期性 CHECKPOINT 缩小崩溃 redo 窗口
        if os.path.exists('/workspace/.local/pg_fast_ckpt.enable') and wl != 'minimal':
            last_ck = st.get('last_ckpt_ts', 0)
            if time.time() - last_ck > 120:
                rcode, _ = pg_psql('CHECKPOINT;', timeout=120)
                if rcode == 0:
                    st['last_ckpt_ts'] = time.time()
                    log('完成周期性 CHECKPOINT（限制 redo 窗口）')

        # 2b. Flink 未运行则从最新完整 checkpoint 恢复
        if os.path.exists('/workspace/.local/auto_flink.enable') and not summary_ok and wl == 'logical':
            if not flink_job_running():
                last_fl = st.get('last_flink_launch_ts', 0)
                if time.time() - last_fl > 120:
                    ck = latest_ckpt()
                    log_f = f'/workspace/.local/logs/flink-job-auto-{time.strftime("%H%M%S")}.log'
                    env = dict(os.environ,
                               GROUP_ID='flink-trail-opt3-v21-10m', STARTUP_MODE='latest',
                               RESTORE_SAVEPOINT=('file://' + ck) if ck else '',
                               CHECKPOINT_MS='120000', LOOKUP_WINDOW_DAYS='45',
                               FLINK_HEAP='2560m', METASPACE_SIZE='768m',
                               BATCH_SIZE='1500', FLUSH_MS='1500')
                    pid = start_detached(['bash', f'{ROOT}/deploy/repro/opt3/02_start_stack.sh'],
                                         env=env, log_path=log_f, append=False)
                    open('/workspace/.local/flink_current_log', 'w').write(log_f + '\n')
                    st['last_flink_launch_ts'] = time.time()
                    log(f'自动启动 Flink (pid={pid}) 从 checkpoint={ck} 恢复，日志 {log_f}')

            # 2c. 确保 29 追平守候在跑
            if not proc_running('29_catchup_then_topup_10m.py') and not os.path.exists('/workspace/.local/chain29_exit_code'):
                if flink_job_running():
                    ptr = '/workspace/.local/flink_current_log'
                    env = dict(os.environ, FLINK_LOG_FILE=(open(ptr).read().strip() if os.path.exists(ptr) else '/workspace/.local/logs/flink-job-v21-resume9.log'))
                    wrap = 'python3 -u /workspace/car-monit-api/deploy/repro/opt3/29_catchup_then_topup_10m.py; echo $? > /workspace/.local/chain29_exit_code'
                    pid = start_detached(['bash', '-c', wrap], env=env,
                                         log_path='/workspace/.local/logs/catchup-10m-auto.out', append=True)
                    log(f'自动启动 29 追平守候 pid={pid}')

    # 3. 31 质量抽检守候
    if not os.path.exists(Q_DONE) and not os.path.exists(f'{FREEZE_OUT}/load_started.flag'):
        if not proc_running('31_post_10m_quality.py'):
            pid = start_detached(['python3', '-u', f'{ROOT}/deploy/repro/opt3/31_post_10m_quality.py'],
                                 log_path='/workspace/.local/logs/31-post10m-auto.out', append=True)
            log(f'自动启动 31 质量抽检守候 pid={pid}')

    # 4. 32 50M 装载链（若因 VM 冻结被杀则重启；若正常退出失败则留现场）
    if not os.path.exists(STAGE_A_DONE) and not os.path.exists('/workspace/.local/chain32_exit_code'):
        if not proc_running('32_stage_b_to_indexa_chain.sh') and not proc_running('30_copy_freeze_50m.sh'):
            wrap = 'bash /workspace/car-monit-api/deploy/repro/opt3/32_stage_b_to_indexa_chain.sh; echo $? > /workspace/.local/chain32_exit_code'
            pid = start_detached(['bash', '-c', wrap],
                                 log_path=f'{FREEZE_OUT}/logs/32-chain-auto.out', append=True)
            log(f'自动启动 32 50M 装载链 pid={pid}')

    # 5. 36 A/B 基准 + 生产恢复 + 增量实测总链
    if not os.path.exists(FINAL_DONE) and not os.path.exists('/workspace/.local/chain36_exit_code') \
            and not os.path.exists(f'{PROD_DIR}/final_chain_failed.json'):
        if not proc_running('36_bench_then_restore_chain.sh') and not proc_running('33_run_menu_ab_bench.sh') \
                and not proc_running('34_restore_prod_final.py'):
            wrap = 'bash /workspace/car-monit-api/deploy/repro/opt3/36_bench_then_restore_chain.sh; echo $? > /workspace/.local/chain36_exit_code'
            pid = start_detached(['bash', '-c', wrap],
                                 log_path=f'{FREEZE_OUT}/logs/36-chain-auto.out', append=True)
            log(f'自动启动 36 基准-恢复-增量总链 pid={pid}')


if __name__ == '__main__':
    main()

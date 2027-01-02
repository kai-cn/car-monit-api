#!/usr/bin/env python3
"""向 jl_data01 追加 1000 万 snapshot + 1000 万 fee 流水并记录前后精确行数。

注意：默认参数会向 jl_data01 真实追加 1000 万行，请在可丢弃的测试库执行；
可用环境变量覆盖：BULK_ROWS（默认 10000000）、SIM_JAR、PGHOST/PGUSER/PGPASSWORD/PGDATABASE。

输出：<EV>/bulk-10m-pre.json、bulk-10m-result.json、bulk-10m.log、bulk-10m-monitor.jsonl
复测基线：car-monit-api 提交 73577b59（2026-12-24 代码状态）。
"""
import datetime
import json
import os
import subprocess
import time
from pathlib import Path

EV = os.environ.get('PERF_EV_DIR') or str(Path(__file__).resolve().parent.parent)
REPO_ROOT = Path(__file__).resolve().parents[5]
JAR = os.environ.get('SIM_JAR') or str(
    REPO_ROOT / 'car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar')

PG_HOST = os.environ.get('PGHOST', '127.0.0.1')
PG_USER = os.environ.get('PGUSER', 'postgres')
PG_DB = os.environ.get('PGDATABASE', 'traffic')
PGPASS = os.environ.get('PGPASSWORD', 'postgres')
PG_ENV = dict(os.environ, PGPASSWORD=PGPASS)
ROWS = os.environ.get('BULK_ROWS', '10000000')

os.makedirs(EV, exist_ok=True)

SNAP = 'jl_data01.ods_rt_szdn_snapshot_flow_addcode'
FEE = 'jl_data01.ods_lwzxsfsj_fee_records_01'


def psql(sql, timeout=600):
    return subprocess.check_output(
        ['psql', '-h', PG_HOST, '-U', PG_USER, '-d', PG_DB, '-At', '-c', sql],
        env=PG_ENV, timeout=timeout).decode().strip()


def main():
    end_dt = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=60)
    end_iso = end_dt.strftime('%Y-%m-%dT%H:%M:%SZ')

    pre = {
        'recordedAt': time.time(),
        'endIso': end_iso,
        'snapCount': int(psql(f'select count(*) from {SNAP}')),
        'feeCount': int(psql(f'select count(*) from {FEE}')),
        'snapMinMax': psql(f"select min(snapshottime)||' / '||max(snapshottime) from {SNAP}"),
        'feeMinMax': psql(f"select min(transtime)||' / '||max(transtime) from {FEE}"),
        'snapSize': psql(f"select pg_size_pretty(pg_total_relation_size('{SNAP}'))"),
        'feeSize': psql(f"select pg_size_pretty(pg_total_relation_size('{FEE}'))"),
    }
    pre_snap_ids = psql(
        f"select string_agg(big_id,' ') from (select big_id from {SNAP} order by snapshottime desc limit 500) t;").split()
    pre_fee_ids = psql(
        f"select string_agg(big_id,' ') from (select big_id from {FEE} order by transtime desc limit 500) t;").split()
    json.dump({'pre': pre, 'preSnapIds': pre_snap_ids, 'preFeeIds': pre_fee_ids},
              open(f'{EV}/bulk-10m-pre.json', 'w'), ensure_ascii=False, indent=2)
    print('PRE', json.dumps(pre, ensure_ascii=False), flush=True)

    args = ['java', '-Xms256m', '-Xmx1024m', '-jar', JAR, '--mode=bulk',
            '--network-source=db', f'--jdbc-url=jdbc:postgresql://{PG_HOST}:5432/{PG_DB}',
            f'--jdbc-user={PG_USER}', f'--jdbc-password={PGPASS}', '--schema=jl_data01',
            '--seed=20261224', '--days=3', f'--end={end_iso}',
            f'--rows={ROWS}',
            f'--table-rows=gantry={ROWS},fee={ROWS},enter=1,exit=1,prov=1,station=1,weight=1,service=1',
            '--seed-trails=false', '--threads=4', '--vehicle-pool=100000',
            '--commit-rows=100000', '--bulk-index-mode=false', '--freeze=false',
            '--copy-format=text', '--skip-analyze=false']

    log_path = f'{EV}/bulk-10m.log'
    logf = open(log_path, 'w')
    be = dict(PG_ENV, CAR_MONIT_SNOWFLAKE_WORKER_ID=os.environ.get('CAR_MONIT_SNOWFLAKE_WORKER_ID', '777'))
    t0 = time.time()
    proc = subprocess.Popen(args, env=be, stdout=logf, stderr=subprocess.STDOUT)
    print('bulk pid', proc.pid, 'started', datetime.datetime.now().isoformat(), flush=True)

    monf = open(f'{EV}/bulk-10m-monitor.jsonl', 'w')
    while True:
        rc = proc.poll()
        elapsed = round(time.time() - t0, 1)
        mem_avail_mb = -1
        try:
            out = subprocess.check_output(['free', '-m']).decode().splitlines()
            mem_avail_mb = int([l for l in out if l.startswith('Mem:')][0].split()[6])
        except Exception:
            pass
        rss_kb = 0
        try:
            rss_kb = int(open(f'/proc/{proc.pid}/status').read().split('VmRSS:')[1].split()[0])
        except Exception:
            pass
        pg_stat = psql("select count(*) filter (where application_name='bulk-gen'), "
                       "count(*) filter (where state='active') from pg_stat_activity where datname='traffic';")
        est = psql(f"select (select reltuples::bigint from pg_class where oid='{SNAP}'::regclass), "
                   f"(select reltuples::bigint from pg_class where oid='{FEE}'::regclass);")
        rec = {'elapsedSec': elapsed, 'rc': rc, 'memAvailMB': mem_avail_mb,
               'bulkRssMB': round(rss_kb / 1024, 1),
               'pgBulkSessionsPgActive': pg_stat, 'estRowsSnapFee': est}
        monf.write(json.dumps(rec) + '\n')
        monf.flush()
        if rc is not None:
            break
        time.sleep(20)

    wall = round(time.time() - t0, 3)
    logf.close()
    monf.close()

    post = {
        'wallSec': wall,
        'rc': proc.returncode,
        'snapCount': int(psql(f'select count(*) from {SNAP}', timeout=1200)),
        'feeCount': int(psql(f'select count(*) from {FEE}', timeout=1200)),
        'snapMinMax': psql(f"select min(snapshottime)||' / '||max(snapshottime) from {SNAP}", timeout=600),
        'feeMinMax': psql(f"select min(transtime)||' / '||max(transtime) from {FEE}", timeout=600),
        'snapSize': psql(f"select pg_size_pretty(pg_total_relation_size('{SNAP}'))"),
        'feeSize': psql(f"select pg_size_pretty(pg_total_relation_size('{FEE}'))"),
    }
    arr_s = ','.join("'%s'" % x for x in pre_snap_ids)
    arr_f = ','.join("'%s'" % x for x in pre_fee_ids)
    post['preSampleSnapSurvived'] = int(psql(f"select count(*) from {SNAP} where big_id in ({arr_s})"))
    post['preSampleFeeSurvived'] = int(psql(f"select count(*) from {FEE} where big_id in ({arr_f})"))
    post['snapPerDay'] = psql(
        f"select to_char(date_trunc('day',snapshottime),'YYYY-MM-DD')||':'||count(*) from {SNAP} "
        f"where snapshottime >= '{end_iso}'::timestamptz - interval '3 days' group by 1 order by 1;")
    post['feePerDay'] = psql(
        f"select to_char(date_trunc('day',transtime),'YYYY-MM-DD')||':'||count(*) from {FEE} "
        f"where transtime >= '{end_iso}'::timestamptz - interval '3 days' group by 1 order by 1;")
    post['deltaSnap'] = post['snapCount'] - pre['snapCount']
    post['deltaFee'] = post['feeCount'] - pre['feeCount']
    post['indexes'] = psql("select string_agg(indexname,',') from pg_indexes where schemaname='jl_data01' "
                           "and tablename in ('ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01');")

    json.dump({'pre': pre, 'post': post}, open(f'{EV}/bulk-10m-result.json', 'w'), ensure_ascii=False, indent=2)
    print('POST', json.dumps(post, ensure_ascii=False), flush=True)


if __name__ == '__main__':
    main()

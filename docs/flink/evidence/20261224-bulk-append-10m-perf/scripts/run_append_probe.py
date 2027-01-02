#!/usr/bin/env python3
"""受控实验：验证 bulk 模式是追加还是覆盖（t1/t2/t3/t3b/t4）。

在独立 schema `bulk_append_probe` 中克隆目标表并插入哨兵行，全程不触碰 jl_data01。
脚本开始会 DROP/CREATE bulk_append_probe，结束时再次 DROP，可重复执行。

输出：<EV>/append-probe-summary.json、<EV>/append-probe-counts.csv、<EV>/t*.log
复测基线：car-monit-api 提交 73577b59（2026-12-24 代码状态）。
"""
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
PG_ENV = dict(os.environ, PGPASSWORD=os.environ.get('PGPASSWORD', 'postgres'))
SCHEMA = 'bulk_append_probe'

SNAP = f'{SCHEMA}.ods_rt_szdn_snapshot_flow_addcode'
FEE = f'{SCHEMA}.ods_lwzxsfsj_fee_records_01'

os.makedirs(EV, exist_ok=True)


def psql(sql, timeout=120):
    return subprocess.check_output(
        ['psql', '-h', PG_HOST, '-U', PG_USER, '-d', PG_DB, '-At', '-v', 'ON_ERROR_STOP=1', '-c', sql],
        env=PG_ENV, timeout=timeout).decode().strip()


def setup_schema():
    psql(f"""
DROP SCHEMA IF EXISTS {SCHEMA} CASCADE;
CREATE SCHEMA {SCHEMA};
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT tablename FROM pg_tables WHERE schemaname='jl_data01' AND tablename IN (
    'ods_rt_szdn_snapshot_flow_addcode','ods_rt_szdn_snapshot_flow_provcapture_addcode',
    'ods_rt_szdn_snapshot_flow_stationcapture_addcode','ods_lwzxsfsj_fee_records_01',
    'ods_lwzxsfsj_fee_station_enter_01','ods_lwzxsfsj_fee_station_exit_01',
    'ods_szdn_province_border_vehicle_weight_newstructure','ods_cxzt_fwqclls') LOOP
    EXECUTE format('CREATE TABLE {SCHEMA}.%I (LIKE jl_data01.%I INCLUDING ALL)', r.tablename, r.tablename);
  END LOOP;
END $$;
INSERT INTO {SNAP} (big_id, platenumber, snapshottime)
SELECT 'SENTINEL-SNAP-' || g, '赣SENTINEL', '2026-12-20 00:00:00'::timestamp FROM generate_series(1,100) g;
INSERT INTO {FEE} (big_id, vehicleplate, transtime)
SELECT 'SENTINEL-FEE-' || g, '赣SENTINEL', '2026-12-20 00:00:00'::timestamp FROM generate_series(1,100) g;
""")


def counts():
    out = psql(f"select (select count(*) from {SNAP}), (select count(*) from {FEE}), "
               f"(select count(*) from {SNAP} where big_id like 'SENTINEL-%'), "
               f"(select count(*) from {FEE} where big_id like 'SENTINEL-%'), "
               f"(select count(*) from {SCHEMA}.ods_lwzxsfsj_fee_station_enter_01), "
               f"(select count(*) from {SCHEMA}.ods_cxzt_fwqclls);")
    return [int(x) for x in out.split('|')]


def run_bulk(tag, extra):
    cmd = ['java', '-Xms256m', '-Xmx1024m', '-jar', JAR, '--mode=bulk', '--network-source=synthetic',
           f'--jdbc-url=jdbc:postgresql://{PG_HOST}:5432/{PG_DB}',
           f'--jdbc-user={PG_USER}', f'--jdbc-password={os.environ.get("PGPASSWORD", "postgres")}',
           f'--schema={SCHEMA}', '--skip-analyze=true', '--copy-format=text'] + extra
    e = dict(PG_ENV, CAR_MONIT_SNOWFLAKE_WORKER_ID=os.environ.get('CAR_MONIT_SNOWFLAKE_WORKER_ID', '777'))
    t0 = time.time()
    p = subprocess.run(cmd, env=e, capture_output=True, text=True)
    wall = round(time.time() - t0, 3)
    open(f'{EV}/{tag}.log', 'w').write(p.stdout + '\n' + p.stderr)
    return {'step': tag, 'rc': p.returncode, 'wallSec': wall, 'counts_after': counts()}


def main():
    setup_schema()
    steps = [{'step': '0_initial', 'counts': counts()}]
    with open(f'{EV}/append-probe-counts.csv', 'w') as f:
        f.write('step,snap_rows,fee_rows,snap_sentinel,fee_sentinel,enter_rows,service_rows\n')
        f.write('0_initial,' + ','.join(map(str, steps[0]['counts'])) + '\n')

    def record(rec):
        steps.append(rec)
        with open(f'{EV}/append-probe-counts.csv', 'a') as f:
            f.write(rec['step'] + ',' + ','.join(map(str, rec['counts_after'])) + '\n')
        print(rec['step'], 'rc=', rec['rc'], 'wall=', rec['wallSec'], 'counts=', rec['counts_after'], flush=True)
        if rec['rc'] != 0:
            print(open(f'{EV}/{rec["step"]}.log').read()[-800:])

    common = ['--rows=5000',
              '--table-rows=gantry=5000,fee=5000,enter=1,exit=1,prov=1,station=1,weight=1,service=1',
              '--days=2', '--threads=2', '--vehicle-pool=5000', '--commit-rows=2000', '--freeze=false',
              '--seed=8888', '--end=2026-12-24T12:00:00Z']

    # t1: 首次非 freeze 批量 -> 追加
    record(run_bulk('t1_default_append', common))
    # t2: 完全相同参数再跑一次（同 seed/同 end/同 worker_id）-> 追加且产生重复业务行
    record(run_bulk('t2_same_seed_again', common))

    s, f = counts()[:2]
    # t3: --resume=true 且目标=当前+3000 -> 追加到目标总数
    record(run_bulk('t3_resume_add_3000', [
        '--rows=5000', f'--table-rows=gantry={s + 3000},fee={f + 3000},enter=1,exit=1,prov=1,station=1,weight=1,service=1',
        '--days=2', '--threads=2', '--vehicle-pool=5000', '--commit-rows=2000', '--freeze=false',
        '--seed=8888', '--end=2026-12-24T12:00:00Z', '--resume=true']))
    # t3b: --resume=true 且目标小于当前 -> 不追加（0 行）
    record(run_bulk('t3b_resume_target_smaller', [
        '--rows=2000', '--table-rows=gantry=2000,fee=2000,enter=1,exit=1,prov=1,station=1,weight=1,service=1',
        '--days=2', '--threads=2', '--vehicle-pool=5000', '--commit-rows=2000', '--freeze=false',
        '--seed=9999', '--end=2026-12-24T12:00:00Z', '--resume=true']))

    dup = psql(f"""select count(*) from (
      select platenumber, snapshottime, gantrycode from {SNAP} where big_id not like 'SENTINEL-%'
      group by 1,2,3 having count(*)>1) d;""")
    non_sent = psql(f"select count(*) from {SNAP} where big_id not like 'SENTINEL-%';")

    # t4: --freeze=true（要求 commit-rows=0、threads=1）-> TRUNCATE 清表，哨兵被清空
    before_freeze = counts()
    record(run_bulk('t4_freeze', [
        '--rows=2000', '--table-rows=gantry=2000,fee=2000,enter=1,exit=1,prov=1,station=1,weight=1,service=1',
        '--days=2', '--threads=1', '--vehicle-pool=5000', '--commit-rows=0', '--freeze=true',
        '--seed=5555', '--end=2026-12-24T12:00:00Z']))

    summary = {'steps': steps, 't1_t2_duplicate_groups_by_plate_time_gantry': int(dup),
               'pre_freeze_counts': before_freeze, 'post_freeze_counts': counts()}
    json.dump(summary, open(f'{EV}/append-probe-summary.json', 'w'), ensure_ascii=False, indent=2)
    print('dup_groups_after_identical_runs=', dup, 'non_sentinel=', non_sent,
          'before_freeze=', before_freeze, 'after_freeze=', counts())


if __name__ == '__main__':
    try:
        main()
    finally:
        try:
            psql(f'DROP SCHEMA IF EXISTS {SCHEMA} CASCADE;')
        except Exception as e:
            print('cleanup scratch schema failed:', e)

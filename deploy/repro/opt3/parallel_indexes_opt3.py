#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""parallel_indexes_opt3.py — 分区父表的逐 leaf 并行建索引 + 父表精确挂载与核验（适配 opt3 codev3）。

修正旧 97_trail_parallel_indexes.py 两点缺陷：
  1. 支持显式 --months 指定目标叶子（不按 size>=1MB 过滤丢分区）；
  2. 父索引先 DROP（或不存在）后由父表 CREATE INDEX（不带 IF NOT EXISTS）自动挂载定义匹配的已有子索引，
     最后逐个核验 pg_inherits 挂载子索引数 == 目标 leaf 数、pg_index.indisvalid == true，防止父索引空壳。

用法：
  python3 parallel_indexes_opt3.py \
    --parent zdata_trail_fitting --index-name ix_trail_v3_cid --child-suffix cid_idx \
    --definition '(cid)' --months 202509,202510,202511 \
    --concurrency 3 --mem 512MB --workers 1 --drop-parent-first \
    --out-dir <evidence>/indexes --tag a_cid
"""
import argparse
import concurrent.futures
import json
import os
import subprocess
import time

PSQL_ENV = dict(os.environ, PGPASSWORD=os.environ.get('PGPASSWORD', 'pg-test-2026'))
PGH = ('-h', '127.0.0.1', '-p', '5433', '-U', 'postgres')


def psql(db, sql, capture=True):
    cmd = ['psql'] + list(PGH) + ['-d', db, '-v', 'ON_ERROR_STOP=1', '-X', '-q', '-tAc', sql]
    r = subprocess.run(cmd, env=PSQL_ENV, capture_output=capture, text=True)
    if r.returncode != 0:
        raise RuntimeError(f'psql failed: {r.stderr.strip() if r.stderr else ""}')
    return r.stdout.strip() if r.stdout else ''


def target_leaves(db, schema, parent, months):
    rows = psql(db, f"""
        SELECT c.relname FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
        WHERE i.inhparent = '{schema}.{parent}'::regclass AND c.relkind = 'r'
        ORDER BY c.relname""").splitlines()
    rows = [r for r in rows if r and not r.endswith('pdefault')]
    if months:
        ms = set(months.split(','))
        rows = [r for r in rows if r[-6:] in ms]
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--db', default='traffic')
    ap.add_argument('--schema', default='jl_data01')
    ap.add_argument('--parent', default='zdata_trail_fitting')
    ap.add_argument('--index-name', required=True)
    ap.add_argument('--child-suffix', default=None)
    ap.add_argument('--definition', required=True)
    ap.add_argument('--months', default='')
    ap.add_argument('--concurrency', type=int, default=3)
    ap.add_argument('--mem', default='512MB')
    ap.add_argument('--workers', type=int, default=1)
    ap.add_argument('--drop-parent-first', action='store_true')
    ap.add_argument('--out-dir', required=True)
    ap.add_argument('--tag', required=True)
    args = ap.parse_args()

    os.makedirs(args.out_dir, exist_ok=True)
    schema, parent = args.schema, args.parent
    suffix = args.child_suffix or args.index_name
    parts = target_leaves(args.db, schema, parent, args.months)
    if not parts:
        raise SystemExit(f'未匹配到任何目标 leaf 分区（parent={parent}, months={args.months}）')

    print(f'[{args.tag}] 目标 leaf {len(parts)} 个: {parts}', flush=True)
    wal0 = int(psql(args.db, 'SELECT wal_bytes FROM pg_stat_wal'))

    if args.drop_parent_first:
        psql(args.db, f'DROP INDEX IF EXISTS {schema}.{args.index_name};')
        print(f'[{args.tag}] 已 DROP 父索引 {schema}.{args.index_name}（如有）', flush=True)

    def build_child(part):
        child_idx = f'{part}_{suffix}'[:63]
        log_path = os.path.join(args.out_dir, f"{args.tag}-{part}.log")
        sql = (f"SET maintenance_work_mem = '{args.mem}';\n"
               f"SET max_parallel_maintenance_workers = {args.workers};\n"
               f"DROP INDEX IF EXISTS {schema}.\"{child_idx}\";\n"
               f"\\timing on\n"
               f"CREATE INDEX \"{child_idx}\" ON {schema}.{part} {args.definition};\n")
        t0 = time.time()
        with open(log_path, 'w', encoding='utf-8') as f:
            r = subprocess.run(['psql'] + list(PGH) + ['-d', args.db, '-v', 'ON_ERROR_STOP=1', '-X'],
                               env=PSQL_ENV, input=sql, stdout=f, stderr=subprocess.STDOUT, text=True)
        dt = time.time() - t0
        print(f'  child {part}: rc={r.returncode} {dt:.2f}s', flush=True)
        return {'part': part, 'child_idx': child_idx, 'rc': r.returncode,
                'elapsed_s': round(dt, 2), 'log': log_path}

    t_start = time.time()
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.concurrency) as ex:
        results = list(ex.map(build_child, parts))
    child_wall = time.time() - t_start
    if any(r['rc'] != 0 for r in results):
        raise SystemExit(f"[{args.tag}] 存在子索引构建失败，见 {args.out_dir}")

    # 父表创建（不带 IF NOT EXISTS）：PG 自动挂载定义匹配的已有子索引
    t1 = time.time()
    paren_def = args.definition
    create_sql = (f"SET maintenance_work_mem = '{args.mem}'; "
                  f"CREATE INDEX {args.index_name} ON {schema}.{parent} {paren_def};")
    log_attach = os.path.join(args.out_dir, f"{args.tag}-attach.log")
    with open(log_attach, 'w', encoding='utf-8') as f:
        r = subprocess.run(['psql'] + list(PGH) + ['-d', args.db, '-v', 'ON_ERROR_STOP=1', '-X'],
                           env=PSQL_ENV, input=create_sql, stdout=f, stderr=subprocess.STDOUT, text=True)
    if r.returncode != 0:
        raise SystemExit(f'[{args.tag}] 父表 CREATE INDEX 失败，见 {log_attach}')
    attach_s = time.time() - t1

    idx_oid = psql(args.db, f"SELECT '{schema}.{args.index_name}'::regclass::oid")
    attached = int(psql(args.db, f'SELECT count(*) FROM pg_inherits WHERE inhparent = {idx_oid}'))
    valid = psql(args.db, f"SELECT indisvalid FROM pg_index WHERE indexrelid = {idx_oid}") == 't'
    if attached < len(parts) or not valid:
        raise SystemExit(f'[{args.tag}] 父子挂载核验失败: attached={attached} target={len(parts)} valid={valid}')

    wal1 = int(psql(args.db, 'SELECT wal_bytes FROM pg_stat_wal'))
    summary = {
        'tag': args.tag, 'index_name': args.index_name, 'definition': args.definition,
        'concurrency': args.concurrency, 'mem': args.mem, 'workers': args.workers,
        'partitions': results, 'child_build_wall_s': round(child_wall, 2),
        'attach_s': round(attach_s, 2), 'attached_children': attached, 'parent_valid': valid,
        'total_wall_s': round(time.time() - t_start, 2), 'wal_delta_mb': round((wal1 - wal0) / 1048576.0, 3),
    }
    out_json = os.path.join(args.out_dir, f"{args.tag}.json")
    json.dump(summary, open(out_json, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
    print(f"[{args.tag}] DONE wall={summary['total_wall_s']}s attached={attached}/{len(parts)} "
          f"valid={valid} wal={summary['wal_delta_mb']}MB -> {out_json}", flush=True)


if __name__ == '__main__':
    main()

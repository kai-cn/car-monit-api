#!/usr/bin/env python3
# PG shared_buffers 敏感性实测（2026-12-26 优化改造）
# 每次切换 shared_buffers 重建 cmt-pg18 容器（复用 /workspace/pgdata），并清理 OS page cache，
# 对同一组代表性 SQL 测冷态/热态 Execution Time 与 shared hit/read 缓冲区统计。
import json, os, re, subprocess, sys, time
import psycopg

OUT = '/workspace/car-monit-api/docs/flink/evidence/20261227-opt2-optimized-25m'
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
S = json.load(open(os.path.join(OUT, 'discover-cache.json')))['samples'] if os.path.exists(os.path.join(OUT, 'discover-cache.json')) \
    else json.load(open('/workspace/car-monit-api/docs/flink/evidence/20261226-opt2-25m-perf/discover-cache.json'))['samples']
PLATE = S['trail_plate']
GANTRY = S['typical_gantry']['gantry_code']
SEC = S['typical_gantry']['section_code']
T0, T1 = '2025-09-01 00:00:00', '2025-11-30 23:59:59'
W0, W1 = '2025-11-24 00:00:00', '2025-11-30 23:59:59'

QUERIES = {
    'snapshot_90d_count': f"""SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode t
        WHERE t.snapshottime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
          AND t.snapshottime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')""",
    'fee_7d_count': f"""SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
        WHERE t.transtime >= to_timestamp('{W0}','yyyy-mm-dd HH24:MI:SS')
          AND t.transtime <= to_timestamp('{W1}','yyyy-mm-dd HH24:MI:SS')""",
    'fee_gantry_90d_top10': f"""SELECT t.big_id, t.fee, dg.gantry_name
        FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
        LEFT JOIN jl_data01.ods_lwzxsfsj_fee_records_01_ext e ON e.big_id = t.big_id
        LEFT JOIN jl_data01.dim_gantry dg ON dg.gantry_id = t.gantry_id
        LEFT JOIN jl_data01.dim_section ds ON ds.section_id = dg.section_id
        WHERE dg.gantry_code = '{GANTRY}' AND ds.section_code = '{SEC}'
          AND t.transtime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
          AND t.transtime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')
        ORDER BY t.transtime DESC LIMIT 10""",
    'snapshot_plate_90d_count': f"""SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode t
        WHERE t.plate = '{PLATE}'
          AND t.snapshottime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
          AND t.snapshottime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')""",
    'trail_plate_90d_top10': f"""SELECT t.big_id, t.extime FROM jl_data01.zdata_trail_fitting t
        WHERE t.plate = '{PLATE}'
          AND t.extime >= to_timestamp('{T0}','yyyy-mm-dd HH24:MI:SS')
          AND t.extime <= to_timestamp('{T1}','yyyy-mm-dd HH24:MI:SS')
        ORDER BY t.extime DESC LIMIT 10""",
}

def restart_pg(shared_buffers):
    # 优雅停止，避免崩溃恢复；容器重建只换 -c 参数，数据目录 /workspace/pgdata 不变
    subprocess.run(['docker', 'stop', '-t', '30', 'cmt-pg18'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.run(['docker', 'rm', '-f', 'cmt-pg18'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    cmd = ['docker', 'run', '-d', '--name', 'cmt-pg18', '-p', '5433:5432', '--shm-size=1g', '--memory=7g',
           '-v', '/workspace/pgdata:/var/lib/postgresql',
           '-e', 'POSTGRES_PASSWORD=pg-test-2026', '-e', 'POSTGRES_DB=traffic', '-e', 'TZ=Asia/Shanghai',
           'postgres:18',
           '-c', 'shared_preload_libraries=pg_stat_statements', '-c', 'dynamic_shared_memory_type=posix',
           '-c', f'shared_buffers={shared_buffers}', '-c', 'effective_cache_size=6GB',
           '-c', 'work_mem=128MB', '-c', 'maintenance_work_mem=768MB',
           '-c', 'max_wal_size=8GB', '-c', 'checkpoint_timeout=30min',
           '-c', 'max_parallel_maintenance_workers=2', '-c', 'max_parallel_workers_per_gather=2',
           '-c', 'random_page_cost=1.1', '-c', 'effective_io_concurrency=200',
           '-c', 'synchronous_commit=off']
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
    for _ in range(60):
        try:
            with psycopg.connect(**PG, connect_timeout=2) as c:
                c.execute('SELECT 1')
            break
        except Exception:
            time.sleep(1)
    time.sleep(2)
    # 清理 OS page cache，保证每次 shared_buffers 测量的冷态起点一致
    subprocess.run(['sh', '-c', 'echo 3 > /proc/sys/vm/drop_caches'], check=False)
    time.sleep(1)

def free_avail():
    out = subprocess.check_output(['free', '-h'], text=True).splitlines()[1]
    return out.split()[-1]

def explain(conn, sql):
    t0 = time.time()
    conn.execute('SET statement_timeout = 0')
    rows = conn.execute('EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) ' + sql).fetchall()
    wall = time.time() - t0
    text = '\n'.join(r[0] for r in rows)
    m = re.search(r'Execution Time:\s*([\d.]+)\s*ms', text)
    exec_s = round(float(m.group(1)) / 1000, 3) if m else None
    mh = re.search(r'shared hit=(\d+)', text)
    mr = re.search(r'shared read=(\d+)', text)
    hit = int(mh.group(1)) if mh else 0
    read = int(mr.group(1)) if mr else 0
    return {'seconds': exec_s if exec_s is not None else round(wall, 3),
            'wall_seconds': round(wall, 3), 'shared_hit_blocks': hit, 'shared_read_blocks': read}

def main():
    settings = sys.argv[1:] or ['1GB', '3GB', '4GB']
    result = {'note': '每次切换 shared_buffers 均重建容器并清理 OS page cache；同一组 EXPLAIN ANALYZE SQL 冷态+2次热态',
              'samples': {'plate': PLATE, 'gantry': GANTRY, 'section': SEC}, 'settings': {}}
    path = os.path.join(OUT, 'buffer-impact.json')
    for sb in settings:
        print(f'=== shared_buffers={sb} restart ===', flush=True)
        restart_pg(sb)
        with psycopg.connect(**PG, autocommit=True) as conn:
            params = {r[0]: r[1] for r in conn.execute(
                "SELECT name, setting FROM pg_settings WHERE name IN "
                "('shared_buffers','effective_cache_size','work_mem','max_parallel_workers_per_gather','random_page_cost')").fetchall()}
            available = free_avail()
            rec = {'pg_settings': params, 'mem_available_after_start': available, 'queries': {}}
            for name, sql in QUERIES.items():
                cold = explain(conn, sql)
                warm = [explain(conn, sql) for _ in range(2)]
                rec['queries'][name] = {'cold': cold, 'warm': warm,
                                        'warm_min': min(w['seconds'] for w in warm)}
                print(f"  {name:28s} cold={cold['seconds']}s(hit={cold['shared_hit_blocks']},read={cold['shared_read_blocks']}) "
                      f"warm={[w['seconds'] for w in warm]}", flush=True)
            result['settings'][sb] = rec
            json.dump(result, open(path, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
    print('saved', path, flush=True)

if __name__ == '__main__':
    main()

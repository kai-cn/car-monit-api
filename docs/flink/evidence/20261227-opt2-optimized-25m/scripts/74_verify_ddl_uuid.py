#!/usr/bin/env python3
# 改造验收：月分区定义/裁剪、UUIDv7 格式与有序性、VACUUM visibility map、数据质量
import json, os, re
import psycopg

OUT = '/workspace/car-monit-api/docs/flink/evidence/20261227-opt2-optimized-25m'
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
UUID7_RE = re.compile(r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')

def main():
    report = {}
    with psycopg.connect(**PG, autocommit=True) as c:
        # 1. 月分区清单与行数
        parts = c.execute("""
            SELECT c.relname, pg_get_expr(c.relpartbound, c.oid), c.reltuples::bigint,
                   pg_size_pretty(pg_total_relation_size(c.oid))
            FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
            WHERE i.inhparent = 'jl_data01.zdata_trail_fitting'::regclass
            ORDER BY 1""").fetchall()
        report['partitions'] = [{'name': a, 'bound': b, 'est_rows': d, 'size': e} for a, b, d, e in parts]
        report['partition_count'] = len(parts)
        report['monthly_partition_count'] = sum(1 for p in report['partitions'] if 'pdefault' not in p['name'])
        report['table_comment'] = c.execute("SELECT obj_description('jl_data01.zdata_trail_fitting'::regclass)").fetchone()[0]

        # 2. 分区裁剪：EXPLAIN (无执行) 检查不同时间窗扫描到的分区数
        pruning = {}
        for label, lo, hi in [('1d', '2025-11-15 00:00:00', '2025-11-15 23:59:59'),
                              ('7d', '2025-11-24 00:00:00', '2025-11-30 23:59:59'),
                              ('90d', '2025-09-01 00:00:00', '2025-11-30 23:59:59'),
                              ('no_window', None, None)]:
            where = ''
            if lo:
                where = f"WHERE t.extime >= to_timestamp('{lo}','yyyy-mm-dd HH24:MI:SS') AND t.extime <= to_timestamp('{hi}','yyyy-mm-dd HH24:MI:SS')"
            plan = '\n'.join(r[0] for r in c.execute(
                f"EXPLAIN SELECT t.big_id FROM jl_data01.zdata_trail_fitting t {where} ORDER BY t.extime DESC LIMIT 10").fetchall())
            scanned = sorted(set(re.findall(r'zdata_trail_fitting_p(\d{6}|default)', plan)))
            pruning[label] = {'scanned_partitions': scanned, 'count': len(scanned), 'plan_head': '\n'.join(plan.splitlines()[:12])}
        report['pruning'] = pruning

        # 3. 精确行数与 UUIDv7 校验
        counts = {}
        for tbl in ['ods_rt_szdn_snapshot_flow_addcode', 'ods_lwzxsfsj_fee_records_01',
                    'ods_lwzxsfsj_fee_records_01_ext', 'zdata_trail_fitting']:
            counts[tbl] = c.execute(f"SELECT count(*) FROM jl_data01.{tbl}").fetchone()[0]
        report['row_counts'] = counts

        # 用样本方式验证（避免 25M 全表正则扫描耗时）
        uuid_check = {}
        samples = {
            'gantry_datauuid': "SELECT datauuid FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE snapshottime >= '2025-11-15' AND snapshottime < '2025-11-16' ORDER BY snapshottime LIMIT 500",
            'gantry_datauuid_random': "SELECT datauuid FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE snapshottime >= '2025-09-10' AND snapshottime < '2025-09-11' LIMIT 500",
        }
        for name, sql in samples.items():
            vals = [r[0] for r in c.execute(sql).fetchall() if r[0]]
            v7 = sum(1 for v in vals if UUID7_RE.match(str(v)))
            uuid_check[name] = {'sample': len(vals), 'uuidv7': v7, 'pct': round(100.0 * v7 / max(1, len(vals)), 2)}
        report['uuidv7_check'] = uuid_check

        # 轨迹点二进制 v2 中的 pointUuid 版本位：byte0=0x02, byte1=N，
        # 首点 dt_ms 为 uvarint(zigzag)，其后紧接 16 字节 point_uuid
        def first_point_uuid(blob):
            if not blob or len(blob) < 4 or blob[0] != 2:
                return None
            off, shift = 2, 0
            while off < len(blob):
                b = blob[off]
                off += 1
                shift += 7
                if not (b & 0x80):
                    break
            u = blob[off:off + 16]
            return u if len(u) == 16 else None

        blob_rows = c.execute("""SELECT trailpoints_bin FROM jl_data01.zdata_trail_fitting
                                 WHERE extime >= '2025-11-15' AND extime < '2025-11-16' LIMIT 200""").fetchall()
        point_v7 = 0
        for (b,) in blob_rows:
            u = first_point_uuid(b)
            if u and (u[6] & 0xF0) == 0x70 and (u[8] & 0xC0) == 0x80:
                point_v7 += 1
        report['trail_point_uuidv7_check'] = {'sample': len(blob_rows), 'uuidv7': point_v7,
                                              'pct': round(100.0 * point_v7 / max(1, len(blob_rows)), 2)}

        # 4. visibility map
        report['visibility_map'] = c.execute("""
            SELECT relname, relpages, relallvisible,
                   CASE WHEN relpages>0 THEN round(100.0*relallvisible/relpages,1) END
            FROM pg_class WHERE oid IN (
              'jl_data01.ods_rt_szdn_snapshot_flow_addcode'::regclass,
              'jl_data01.ods_lwzxsfsj_fee_records_01'::regclass,
              'jl_data01.ods_lwzxsfsj_fee_records_01_ext'::regclass)
            ORDER BY 1""").fetchall()

        # 5. 上次 NULL 字段的修复情况
        report['fee_field_completeness'] = c.execute("""
            SELECT count(*) AS n,
                   count(vehicle_class) AS vehicle_class,
                   count(vehicle_type) AS vehicle_type,
                   count(media_type) AS media_type
            FROM jl_data01.ods_lwzxsfsj_fee_records_01
            WHERE transtime >= '2025-11-15' AND transtime < '2025-11-16'""").fetchone()
        report['fee_ext_field_completeness'] = c.execute("""
            SELECT count(*) AS n, count(big_id) AS big_id, count(consume_time) AS consume_time
            FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext
            WHERE big_id IN (SELECT big_id FROM jl_data01.ods_lwzxsfsj_fee_records_01
                             WHERE transtime >= '2025-11-15' AND transtime < '2025-11-16' LIMIT 5000)""").fetchone()

    os.makedirs(OUT, exist_ok=True)
    path = os.path.join(OUT, 'verify-ddl-uuid.json')
    json.dump(report, open(path, 'w', encoding='utf-8'), ensure_ascii=False, indent=2, default=str)
    print(json.dumps(report, ensure_ascii=False, indent=2, default=str))
    print('saved', path)

if __name__ == '__main__':
    main()

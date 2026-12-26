#!/usr/bin/env python3
"""为 opt2 + 扩展表环境生成千万级真实感流水数据（snapshot 门架牌识 / feeRecord 门架交易）。

用法:
  python3 60_generate_10m_opt2.py [--snapshot-rows 10000000] [--fee-rows 10000000]
                                  [--trail-rows 0] [--reset] [--profile-out path]

特性:
  * 所有生成行使用独立 big_id 段: snapshot 700000000000000000+, fee 710000000000000000+,
    trail 720000000000000000+，--reset 只清理本脚本生成段，不影响基准夹具数据。
  * 车辆池 100,000 辆，三张表按同一车辆池生成，保证车牌/车型/车种/轴数/颜色可关联。
  * 时间范围 2025-09-01 00:00:00 ~ 2025-11-30 23:59:59（91 天，与基准 dump 一致）。
  * feeRecord 同步写入 1:1 扩展表 ods_lwzxsfsj_fee_records_01_ext（75 列中的核心业务列）。
  * 轨迹行复用已有 codec v2 trailpoints_bin 夹具（按同一车辆池/时间范围铺开），用于历史轨迹菜单实测。
"""
import argparse
import json
import math
import os
import time

import psycopg

PG = dict(host=os.environ.get('PGHOST', '127.0.0.1'),
          port=int(os.environ.get('PGPORT', '5433')),
          user=os.environ.get('PGUSER', 'postgres'),
          password=os.environ.get('PGPASSWORD', 'pg-test-2026'),
          dbname=os.environ.get('PGDATABASE', 'traffic'))

SNAP_BASE = 700000000000000000
FEE_BASE = 710000000000000000
TRAIL_BASE = 720000000000000000
POOL_SIZE = 100000
DAYS = 91
RANGE_SECONDS = DAYS * 86400


def q(conn, sql, params=None):
    with conn.cursor() as cur:
        cur.execute(sql, params)
        return cur.fetchall()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--snapshot-rows', type=int, default=10_000_000)
    ap.add_argument('--fee-rows', type=int, default=10_000_000)
    ap.add_argument('--trail-rows', type=int, default=0)
    ap.add_argument('--reset', action='store_true')
    ap.add_argument('--profile-out', default='')
    args = ap.parse_args()

    t0 = time.time()
    conn = psycopg.connect(**PG, autocommit=True)
    cur = conn.cursor()
    cur.execute("SET statement_timeout = 0")
    cur.execute("SET maintenance_work_mem = '512MB'")
    cur.execute("SET work_mem = '128MB'")
    cur.execute("SET synchronous_commit = off")
    print(f"[gen] connected, snapshot={args.snapshot_rows} fee={args.fee_rows} trail={args.trail_rows}")

    # ---------- 车辆池 ----------
    cur.execute("DROP TABLE IF EXISTS perf_vehicle_pool")
    cur.execute("""
        CREATE TEMP TABLE perf_vehicle_pool AS
        SELECT idx,
               (ARRAY['赣','粤','湘','鄂','皖','浙','苏','闽','鲁','豫'])[1 + (idx %% 10)]
                 || chr(65 + ((idx / 10) %% 26)::int)
                 || lpad(upper(to_hex(idx)), 5, '0') AS plate,
               (ARRAY[1,2,4,5,94])[1 + (idx %% 5)]::smallint AS plate_color,
               (1 + (idx %% 30))::smallint AS car_type,
               (idx %% 2)::smallint AS vehicle_class,
               (1 + (idx %% 11))::smallint AS vehicle_type,
               (ARRAY[2,3,4,6])[1 + (idx %% 4)]::smallint AS axle_count,
               (1500 + (idx %% 45000))::int AS weight
        FROM generate_series(0, %s - 1) idx
    """, (POOL_SIZE,))
    cur.execute("CREATE UNIQUE INDEX ON perf_vehicle_pool(idx)")
    cur.execute("ANALYZE perf_vehicle_pool")
    print(f"[gen] vehicle pool ready ({POOL_SIZE}) in {time.time()-t0:.1f}s")

    # ---------- 清理旧生成段 ----------
    if args.reset:
        cur.execute("DELETE FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE big_id >= %s AND big_id < %s",
                    (SNAP_BASE, FEE_BASE))
        cur.execute("DELETE FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext WHERE big_id >= %s AND big_id < %s",
                    (FEE_BASE, TRAIL_BASE))
        cur.execute("DELETE FROM jl_data01.ods_lwzxsfsj_fee_records_01 WHERE big_id >= %s AND big_id < %s",
                    (FEE_BASE, TRAIL_BASE))
        cur.execute("DELETE FROM jl_data01.zdata_trail_fitting WHERE big_id >= %s AND big_id < %s",
                    (TRAIL_BASE, TRAIL_BASE + 1000000000000))
        print(f"[gen] reset old generated segments in {time.time()-t0:.1f}s")

    # ---------- snapshot (门架牌识) ----------
    if args.snapshot_rows > 0:
        t1 = time.time()
        cur.execute("""
            INSERT INTO jl_data01.ods_rt_szdn_snapshot_flow_addcode (
                big_id, snapshottime, receivedtime, loadtime, lon, lat, device_ip,
                siteid, gantry_id, road_id, section_id, toll_id, org_id, laneid,
                plate_color, plate_type, plate_confidence, car_brand, car_color, car_type,
                direction, gradelevel, datasource, cameratype, plate, datauuid, snap_picture_path
            )
            SELECT
                %s + s.n,
                ts,
                ts - ((s.n %% 30) || ' seconds')::interval,
                ts + ((1 + s.n %% 2) || ' days')::interval + ((s.n %% 3600) || ' seconds')::interval,
                g.lon + ((s.n %% 1000) - 500)::int,
                g.lat + (((s.n / 1000) %% 1000) - 500)::int,
                g.device_ip,
                (1 + (s.n %% 20))::smallint,
                g.gantry_id,
                g.road_id,
                g.section_id,
                g.toll_id,
                g.org_id,
                (1 + (s.n %% 8))::smallint,
                v.plate_color,
                (1 + (s.n %% 4))::smallint,
                (85 + (s.n %% 15))::smallint,
                (s.n %% 98)::smallint,
                (1 + (s.n %% 10))::smallint,
                v.car_type,
                (s.n %% 2)::smallint,
                1::smallint,
                (1 + (s.n %% 4))::smallint,
                (1 + (s.n %% 4))::smallint,
                v.plate,
                md5('snap' || s.n)::uuid,
                'http://jxjt.isilon.com/lwcllssjcj/trailPhotos/GantryHuawei/'
                  || to_char(ts, 'YYYYMMDD') || '/36.107.'
                  || (100 + (s.n %% 155))::text || '.' || (1 + (s.n %% 254))::text
                  || '_' || to_char(ts, 'YYYYMMDDHH24MISS') || '.jpg'
            FROM generate_series(1::bigint, %s) AS s(n)
            CROSS JOIN LATERAL (
                SELECT timestamp '2025-09-01 00:00:00'
                       + ((s.n * 2654435761::bigint) %% %s) * interval '1 second' AS ts
            ) x
            JOIN perf_vehicle_pool v ON v.idx = (s.n %% %s)
            JOIN jl_data01.dim_gantry g ON g.gantry_id = 1 + ((s.n * 7919) %% 1551)
        """, (SNAP_BASE, args.snapshot_rows, RANGE_SECONDS, POOL_SIZE))
        cur.execute("ANALYZE jl_data01.ods_rt_szdn_snapshot_flow_addcode")
        print(f"[gen] snapshot {args.snapshot_rows} rows in {time.time()-t1:.1f}s")

    # ---------- feeRecord (门架交易) ----------
    if args.fee_rows > 0:
        t1 = time.time()
        cur.execute("""
            INSERT INTO jl_data01.ods_lwzxsfsj_fee_records_01 (
                big_id, transtime, entime, receivetime, lastgantrytime, load_time,
                gantry_id, gantry_type, gantry_order_num, entry_station_id, entry_lane_id,
                plate_color, media_type, trade_type, trans_type, service_type, axle_count,
                total_weight, obu_id, fee, pay_fee, discount_fee, fee_mileage,
                path_fit_flag, match_status, deal_status, pass_state, obu_pass_state,
                trade_result, obu_trade_result, rate_fit_count, rate_version, grade_level,
                plate, vehicle_class, vehicle_type, trans_fee, terminal_no, terminal_trans_no,
                entry_lane_type, cid
            )
            SELECT
                %s + s.n,
                ts,
                ts - ((1800 + (s.n %% 18000)) || ' seconds')::interval,
                ts + ((s.n %% 30) || ' seconds')::interval,
                ts - ((60 + (s.n %% 1200)) || ' seconds')::interval,
                ts + ((1 + s.n %% 2) || ' days')::interval,
                (1 + ((s.n * 7919) %% 1551))::smallint,
                1::smallint,
                (101 + (s.n %% 2) * 100)::int,
                (1 + ((s.n * 3571) %% 912))::smallint,
                (1 + (s.n %% 8))::smallint,
                v.plate_color,
                1::smallint,
                (s.n %% 2)::smallint,
                9::smallint,
                1::smallint,
                v.axle_count,
                v.weight,
                (1 + ((s.n * 499) %% 382))::int,
                fee,
                fee - (fee / 20),
                fee / 20,
                (1000 + ((s.n * 97) %% 60000))::int,
                (s.n %% 2)::smallint,
                ((s.n / 2) %% 2)::smallint,
                (s.n %% 2)::smallint,
                1::smallint,
                1::smallint,
                0::smallint,
                0::smallint,
                (s.n %% 8)::smallint,
                (1 + (s.n %% 4))::smallint,
                1::smallint,
                v.plate,
                v.vehicle_class,
                v.vehicle_type,
                0::int,
                (36515811990000 + (s.n %% 1000000))::bigint,
                (1000000 + (s.n %% 9000000))::bigint,
                (1 + (s.n %% 3))::smallint,
                md5('cid' || s.n)
            FROM generate_series(1::bigint, %s) AS s(n)
            CROSS JOIN LATERAL (
                SELECT timestamp '2025-09-01 00:00:00'
                       + ((s.n * 40503::bigint + 99991) %% %s) * interval '1 second' AS ts,
                       (100 + ((s.n * 37) %% 20000))::int AS fee
            ) x
            JOIN perf_vehicle_pool v ON v.idx = (s.n %% %s)
        """, (FEE_BASE, args.fee_rows, RANGE_SECONDS, POOL_SIZE))
        print(f"[gen] fee main {args.fee_rows} rows in {time.time()-t1:.1f}s")

        t1 = time.time()
        cur.execute("""
            INSERT INTO jl_data01.ods_lwzxsfsj_fee_records_01_ext (
                big_id, algorithm_identifier, antenna_id, balance_after, balance_before,
                card_fee_sum_after, card_fee_sum_before, computer_order, consume_time,
                cpu_card_id, cpu_card_type, cpu_end_date, cpu_issue_id, cpu_net_id,
                cpu_start_date, cpu_version, discount_fee_group, fee_calc_result,
                fee_calc_special, fee_calc_specials, fee_group, fee_info1, fee_info2, fee_info3,
                fee_prov_begin_hex, fee_spare1, fee_spare2, key_version,
                nocard_times_after, nocard_times_before, obu_electrical, obu_end_date,
                obu_fee_sum_after, obu_fee_sum_before, obu_info_type_read, obu_info_type_write,
                obu_issue_id, obu_mileage_after, obu_mileage_before, obu_pay_fee_sum_after,
                obu_pay_fee_sum_before, obu_prov_fee_sum_after, obu_prov_fee_sum_before,
                obu_prov_pay_fee_sum_after, obu_prov_pay_fee_sum_before,
                obu_prov_trade_succ_num_after, obu_prov_trade_succ_num_before, obu_sign,
                obu_start_date, obu_state, obu_total_trade_succ_num_after,
                obu_total_trade_succ_num_before, obu_version, pay_fee_group, prov_min_fee,
                province_num_after, province_num_before, rate_compute, read_ciphertext_verify,
                tac, trans_no, vehicle_height, vehicle_length, vehicle_seat, vehicle_sign,
                vehicle_user_type, vehicle_width, verify_code
            )
            SELECT
                t.big_id,
                1::smallint, 1::smallint,
                (2000000000 - ((t.big_id - %s) * 13 %% 100000000))::bigint,
                (2000000000 - ((t.big_id - %s) * 13 %% 100000000) + t.pay_fee)::bigint,
                t.fee::bigint, 0::bigint,
                1::smallint,
                (100 + ((t.big_id - %s) %% 900))::int,
                lpad((2053239300000000 + ((t.big_id - %s) %% 100000000))::text, 16, '0'),
                (1 + ((t.big_id - %s) %% 2))::smallint,
                '20311014', '江西', '3601', '20211014', '64',
                '0|12|7', 0::smallint, (-1)::smallint, 0::smallint, '0|234|126',
                'G:G003536' || lpad(((t.gantry_id)::text), 12, '0')
                  || '|T:' || to_char(t.transtime, 'YYYY-MM-DD"T"HH24:MI:SS')
                  || '|ES:3601290F|ET:' || to_char(t.transtime, 'YYYY-MM-DD"T"HH24:MI:SS')
                  || '|VT:' || t.vehicle_type::text || '|AC:' || t.axle_count::text,
                '0|0|0',
                ((t.big_id - %s) %% 999999)::text,
                '000000', '379', '0', '0',
                0::smallint, 0::smallint, 100::smallint, '20311014',
                t.fee, 0,
                0::smallint, 0::smallint,
                '江西',
                t.fee_mileage, 0,
                t.pay_fee, 0,
                t.fee, 0,
                t.pay_fee, 0,
                1, 0, 0::smallint,
                '20211014', '00',
                1, 0, '64', '0|234|126', t.fee,
                1::smallint, 0::smallint, 0::smallint, 0::smallint,
                '3F1C6D96',
                lpad(((t.big_id - %s) %% 100000000)::text, 8, '0'),
                (1500 + ((t.big_id - %s) %% 1500))::int,
                (4000 + ((t.big_id - %s) %% 8000))::int,
                '5', '0', 0::smallint,
                (1800 + ((t.big_id - %s) %% 600))::int,
                '1234567890ABCDEF12345678'
            FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
            WHERE t.big_id >= %s AND t.big_id < %s
        """, tuple([FEE_BASE] * 10 + [FEE_BASE, TRAIL_BASE]))
        ext_rows = cur.rowcount
        cur.execute("ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01")
        cur.execute("ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01_ext")
        print(f"[gen] fee ext inserted={ext_rows} target={args.fee_rows} in {time.time()-t1:.1f}s")

    # ---------- trail (车辆历史轨迹) ----------
    if args.trail_rows > 0:
        t1 = time.time()
        # 取已有 codec v2 轨迹行作为二进制模板（按 row_number 取 200 条非空模板轮换）
        cur.execute("""
            CREATE TEMP TABLE perf_trail_tpl AS
            SELECT row_number() OVER () AS rn, t.*
            FROM (
                SELECT big_id, extime, entime, en_station_id, ex_station_id,
                       en_lane_id, ex_lane_id, en_axle_count, en_vehicle_class,
                       ex_vehicle_class, en_vehicle_type, ex_vehicle_type,
                       en_weight, ex_weight, trail_type, point_count, trailpoints_bin
                FROM jl_data01.zdata_trail_fitting
                WHERE length(trailpoints_bin) BETWEEN 100 AND 4000
                  AND point_count >= 2
                LIMIT 200
            ) t
        """)
        cur.execute("SELECT count(*) FROM perf_trail_tpl")
        tpl_n = cur.fetchone()[0]
        if tpl_n == 0:
            raise RuntimeError('no trailpoints_bin template found')
        cur.execute("""
            INSERT INTO jl_data01.zdata_trail_fitting (
                big_id, extime, entime, en_station_id, ex_station_id, en_lane_id, ex_lane_id,
                en_axle_count, en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type,
                en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin, cid
            )
            SELECT
                %s + s.n,
                ts,
                ts - ((1800 + (s.n %% 10800)) || ' seconds')::interval,
                (1 + ((s.n * 3571) %% 912))::smallint,
                (1 + ((s.n * 1237) %% 912))::smallint,
                (1 + (s.n %% 8))::smallint,
                (1 + ((s.n / 3) %% 8))::smallint,
                v.axle_count,
                v.vehicle_class, v.vehicle_class,
                v.vehicle_type, v.vehicle_type,
                v.weight, v.weight,
                0::smallint,
                tpl.point_count,
                v.plate,
                tpl.trailpoints_bin,
                decode(md5('trail' || s.n), 'hex')
            FROM generate_series(1::bigint, %s) AS s(n)
            CROSS JOIN LATERAL (
                SELECT timestamp '2025-09-01 00:00:00'
                       + ((s.n * 15485863::bigint + 7919) %% %s) * interval '1 second' AS ts
            ) x
            JOIN perf_vehicle_pool v ON v.idx = (s.n %% %s)
            JOIN perf_trail_tpl tpl ON tpl.rn = 1 + ((s.n * 31) %% %s)
        """, (TRAIL_BASE, args.trail_rows, RANGE_SECONDS, POOL_SIZE, tpl_n))
        cur.execute("ANALYZE jl_data01.zdata_trail_fitting")
        print(f"[gen] trail {args.trail_rows} rows in {time.time()-t1:.1f}s")

    # ---------- 统计与 profile ----------
    counts = {}
    for name, sql in [
        ('snapshot_total', "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode"),
        ('snapshot_generated', f"SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE big_id >= {SNAP_BASE} AND big_id < {FEE_BASE}"),
        ('fee_total', "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01"),
        ('fee_generated', f"SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 WHERE big_id >= {FEE_BASE} AND big_id < {TRAIL_BASE}"),
        ('fee_ext_generated', f"SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_ext WHERE big_id >= {FEE_BASE} AND big_id < {TRAIL_BASE}"),
        ('trail_total', "SELECT count(*) FROM jl_data01.zdata_trail_fitting"),
        ('trail_generated', f"SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE big_id >= {TRAIL_BASE}"),
    ]:
        cur.execute(sql)
        counts[name] = cur.fetchone()[0]

    # 选择样例条件（用于前端多条件性能测试）
    cur.execute("""SELECT plate, count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
                   WHERE big_id >= %s GROUP BY plate ORDER BY count(*) DESC, plate LIMIT 1""", (SNAP_BASE,))
    sample_plate = cur.fetchone()[0]
    cur.execute("""SELECT g.gantry_code, s.section_code, g.gantry_name, s.section_name
                   FROM jl_data01.dim_gantry g JOIN jl_data01.dim_section s ON s.section_id = g.section_id
                   WHERE g.gantry_id = 1""")
    gantry_code, section_code, gantry_name, section_name = cur.fetchone()
    cur.execute("""SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
                   WHERE big_id >= %s AND plate = %s AND snapshottime >= '2025-09-01' AND snapshottime < '2025-12-01'""",
                (SNAP_BASE, sample_plate))
    plate_snap_cnt = cur.fetchone()[0]
    cur.execute("""SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01
                   WHERE big_id >= %s AND plate = %s AND transtime >= '2025-09-01' AND transtime < '2025-12-01'""",
                (FEE_BASE, sample_plate))
    plate_fee_cnt = cur.fetchone()[0]
    cur.execute("""SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode t
                   JOIN jl_data01.dim_gantry g ON g.gantry_id=t.gantry_id
                   JOIN jl_data01.dim_section s ON s.section_id=g.section_id
                   WHERE t.big_id >= %s AND g.gantry_code=%s AND s.section_code=%s
                     AND t.snapshottime >= '2025-09-01' AND t.snapshottime < '2025-12-01'""",
                (SNAP_BASE, gantry_code, section_code))
    gantry_snap_cnt = cur.fetchone()[0]
    cur.execute("""SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 t
                   JOIN jl_data01.dim_gantry g ON g.gantry_id=t.gantry_id
                   JOIN jl_data01.dim_section s ON s.section_id=g.section_id
                   WHERE t.big_id >= %s AND g.gantry_code=%s AND s.section_code=%s
                     AND t.transtime >= '2025-09-01' AND t.transtime < '2025-12-01'""",
                (FEE_BASE, gantry_code, section_code))
    gantry_fee_cnt = cur.fetchone()[0]
    cur.execute("""SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate=%s""", (sample_plate,))
    trail_plate_cnt = cur.fetchone()[0]

    profile = {
        'snapshot_rows': args.snapshot_rows,
        'fee_rows': args.fee_rows,
        'trail_rows': args.trail_rows,
        'time_range': ['2025-09-01 00:00:00', '2025-11-30 23:59:59'],
        'counts': counts,
        'sample': {
            'plate': sample_plate,
            'plate_snapshot_rows_90d': plate_snap_cnt,
            'plate_fee_rows_90d': plate_fee_cnt,
            'trail_rows_for_plate': trail_plate_cnt,
            'gantry_code': gantry_code,
            'gantry_name': gantry_name,
            'section_code': section_code,
            'section_name': section_name,
            'gantry_snapshot_rows_90d': gantry_snap_cnt,
            'gantry_fee_rows_90d': gantry_fee_cnt,
        },
        'elapsed_seconds': round(time.time() - t0, 1),
    }
    print(json.dumps(profile, ensure_ascii=False, indent=2))
    if args.profile_out:
        with open(args.profile_out, 'w', encoding='utf-8') as f:
            json.dump(profile, f, ensure_ascii=False, indent=2)
    conn.close()


if __name__ == '__main__':
    main()

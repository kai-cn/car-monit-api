#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
数据集物理合理性校验（不依赖 Java 工具）。

与 verify-dataset.sh 的分工：
  - verify-dataset.sh 用 SQL 检查行数/空值/索引/分区，适合当 CI 门禁；
  - 本脚本额外解析 trailpoints JSON，按经纬度与时间戳计算相邻点隐含速度，
    并做跨表一致性抽样。这些检查能发现「结构合法但物理不可能」的数据
    （历史 SELF-04：下行门架序列反向，速度 4000 km/h，SQL 检查看不出来）。

用法：
  PGHOST=127.0.0.1 PGDATABASE=ruoyi PGUSER=gaussdb PGPASSWORD=gaussdb \
  EXPECT_GANTRY=16000000 EXPECT_SIDE=650000 EXPECT_TRAIL=650000 \
  python3 scripts/check-dataset-quality.py --sample=2000 --out=quality.txt
"""
import argparse
import json
import math
import os
import sys
from datetime import datetime, timezone, timedelta

import psycopg2

PG = dict(
    host=os.environ.get("PGHOST", "127.0.0.1"),
    port=int(os.environ.get("PGPORT", "5432")),
    dbname=os.environ.get("PGDATABASE", "ruoyi"),
    user=os.environ.get("PGUSER", "gaussdb"),
    password=os.environ.get("PGPASSWORD", "gaussdb"),
)
SCHEMA = os.environ.get("PGSCHEMA", "jl_data01")
TZ = timezone(timedelta(hours=8))
MAX_SPEED_KMH = 200.0

FAILED = []


def check(name, value, ok, detail=""):
    status = "PASS" if ok else "FAIL"
    if not ok:
        FAILED.append(name)
    print("%s|%s|%s|%s" % (name, value, status, detail))


def count(cur, sql, params=None):
    cur.execute(sql, params or ())
    return cur.fetchone()[0]


def haversine_m(lon1, lat1, lon2, lat2):
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


def parse_time(text):
    # 2026-12-07T10:00:00.000+08:00
    return datetime.fromisoformat(text)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sample", type=int, default=2000, help="轨迹抽样条数")
    ap.add_argument("--out", default="", help="文本报告输出路径")
    args = ap.parse_args()

    report = []
    if args.out:
        report = open(args.out, "w", encoding="utf-8")

    def emit(line=""):
        print(line)
        if report:
            report.write(line + "\n")
            report.flush()

    # 用 emit 覆盖 check 的输出目标
    global print
    _stdout = sys.stdout
    print = lambda *a, **k: _stdout.write(" ".join(str(x) for x in a) + "\n")

    exp_gantry = int(os.environ.get("EXPECT_GANTRY", "0"))
    exp_side = int(os.environ.get("EXPECT_SIDE", "0"))
    exp_trail = int(os.environ.get("EXPECT_TRAIL", exp_side))

    conn = psycopg2.connect(**PG)
    conn.set_session(readonly=True, autocommit=False)
    cur = conn.cursor()
    emit("# 数据集质量校验 %s schema=%s" % (datetime.now(TZ).isoformat(), SCHEMA))

    # 1) 行数
    gantry = count(cur, "SELECT count(*) FROM %s.ods_rt_szdn_snapshot_flow_addcode" % SCHEMA)
    trail = count(cur, "SELECT count(*) FROM %s.zdata_trail_fitting" % SCHEMA)
    emit("rows|gantry=%d trail=%d" % (gantry, trail))
    if exp_gantry:
        emit("gantry_exact|%d|%s" % (gantry, "PASS" if gantry == exp_gantry else "FAIL"))
        if gantry != exp_gantry:
            FAILED.append("gantry_exact")
    if exp_trail:
        emit("trail_exact|%d|%s" % (trail, "PASS" if trail == exp_trail else "FAIL"))
        if trail != exp_trail:
            FAILED.append("trail_exact")
    if exp_side:
        for t in ["ods_lwzxsfsj_fee_records_01", "ods_lwzxsfsj_fee_station_enter_01",
                  "ods_lwzxsfsj_fee_station_exit_01", "ods_rt_szdn_snapshot_flow_provcapture_addcode",
                  "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
                  "ods_szdn_province_border_vehicle_weight_newstructure", "ods_cxzt_fwqclls"]:
            n = count(cur, "SELECT count(*) FROM %s.%s" % (SCHEMA, t))
            ok = n == exp_side
            emit("%s|%d|%s" % (t, n, "PASS" if ok else "FAIL"))
            if not ok:
                FAILED.append(t)

    # 2) 空值 / 未来时间
    null_gantry = count(cur, "SELECT count(*) FROM %s.ods_rt_szdn_snapshot_flow_addcode "
                             "WHERE platenumber IS NULL OR snapshottime IS NULL OR big_id IS NULL" % SCHEMA)
    check("gantry_null_key", null_gantry, null_gantry == 0)
    future_gantry = count(cur, "SELECT count(*) FROM %s.ods_rt_szdn_snapshot_flow_addcode "
                                "WHERE snapshottime > now()" % SCHEMA)
    check("gantry_future_time", future_gantry, future_gantry == 0)
    null_trail = count(cur, "SELECT count(*) FROM %s.zdata_trail_fitting "
                             "WHERE trailpoints IS NULL OR array_length(trailpoints,1) IS NULL "
                             "OR envehicleid IS NULL OR entime IS NULL OR extime IS NULL" % SCHEMA)
    check("trail_null_key", null_trail, null_trail == 0)
    future_trail = count(cur, "SELECT count(*) FROM %s.zdata_trail_fitting WHERE extime > now()" % SCHEMA)
    check("trail_future_time", future_trail, future_trail == 0)

    # 3) cid 唯一 / 点数 / 类型
    dup = count(cur, "SELECT count(*) FROM (SELECT cid FROM %s.zdata_trail_fitting "
                     "GROUP BY cid HAVING count(*) > 1) x" % SCHEMA)
    check("duplicate_cid", dup, dup == 0)
    avg_pts, min_pts, max_pts = (0, 0, 0)
    cur.execute("SELECT round(avg(array_length(trailpoints,1))::numeric,2), "
                "min(array_length(trailpoints,1)), max(array_length(trailpoints,1)) "
                "FROM %s.zdata_trail_fitting" % SCHEMA)
    row = cur.fetchone()
    if row and row[0] is not None:
        avg_pts, min_pts, max_pts = float(row[0]), int(row[1]), int(row[2])
    check("trail_point_count", "avg=%.2f min=%d max=%d" % (avg_pts, min_pts, max_pts),
          avg_pts >= 2 and min_pts >= 2)
    cur.execute("SELECT trailtype, count(*) FROM %s.zdata_trail_fitting GROUP BY trailtype ORDER BY 1" % SCHEMA)
    dist = {int(r[0]): int(r[1]) for r in cur.fetchall()}
    check("trailtype_distribution", dist, dist.get(0, 0) > 0 and dist.get(1, 0) > 0)

    # 4) 物理合理性：抽样解析 trailpoints，检查时间单调 + 速度
    sample_rows = max(1, min(args.sample, 100000))
    cur.execute("SELECT cid, envehicleid, entime, extime, trailpoints FROM %s.zdata_trail_fitting "
                "ORDER BY random() LIMIT %d" % (SCHEMA, sample_rows))
    rows = cur.fetchall()
    bad_order = 0
    bad_speed = 0
    empty = 0
    max_seen = 0.0
    checked_points = 0
    for cid, plate, entime, extime, points in rows:
        if not points:
            empty += 1
            continue
        parsed = []
        bad_json = False
        for p in points:
            try:
                parsed.append(json.loads(p))
            except Exception:
                bad_json = True
                break
        if bad_json:
            bad_order += 1
            continue
        times = [parse_time(p["captureTime"]) for p in parsed]
        if any(times[i] > times[i + 1] for i in range(len(times) - 1)):
            bad_order += 1
        for i in range(len(parsed) - 1):
            a, b = parsed[i], parsed[i + 1]
            dt = (times[i + 1] - times[i]).total_seconds()
            if dt <= 0:
                bad_order += 1
                continue
            try:
                dist = haversine_m(float(a["lon"]), float(a["lat"]),
                                   float(b["lon"]), float(b["lat"]))
            except Exception:
                continue
            speed = dist / dt * 3.6
            checked_points += 1
            max_seen = max(max_seen, speed)
            if speed > MAX_SPEED_KMH:
                bad_speed += 1
    check("trail_sample_rows", len(rows), len(rows) > 0)
    check("trail_empty_points", empty, empty == 0)
    check("trail_time_order_violation", bad_order, bad_order == 0)
    check("trail_speed_violation", "%d/%d points, max=%.1f km/h" % (bad_speed, checked_points, max_seen),
          bad_speed == 0, "threshold=%.0f km/h" % MAX_SPEED_KMH)

    # 5) 跨表一致性：抽 100 条轨迹，检查同车牌在窗口内确有门架流水
    cur.execute("SELECT cid, envehicleid, entime, extime FROM %s.zdata_trail_fitting "
                "ORDER BY random() LIMIT 100" % SCHEMA)
    samples = cur.fetchall()
    miss = 0
    checked = 0
    for cid, plate, entime, extime in samples:
        if not plate or not entime or not extime:
            continue
        checked += 1
        n = count(cur, "SELECT count(*) FROM %s.ods_rt_szdn_snapshot_flow_addcode "
                       "WHERE platenumber = %%s AND snapshottime >= %%s AND snapshottime <= %%s"
                  % SCHEMA, (plate, entime, extime))
        if n == 0:
            miss += 1
    check("cross_table_gantry", "missing=%d/%d" % (miss, checked), checked > 0 and miss == 0)

    emit("")
    emit("SUMMARY|%s|failed=%d" % ("PASS" if not FAILED else "FAIL", len(FAILED)))
    if FAILED:
        emit("FAILED_ITEMS|" + ",".join(FAILED))
    conn.rollback()
    conn.close()
    if report:
        report.close()
    return 0 if not FAILED else 1


if __name__ == "__main__":
    sys.exit(main())

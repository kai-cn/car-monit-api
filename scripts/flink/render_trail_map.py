#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 zdata_trail_fitting.trailpoints 渲染成可交互地图 + 离线 SVG 预览。

用法：
  python3 scripts/flink/render_trail_map.py --plate 赣A12345 \
      --output runtime-logs/trail-赣A12345.html
依赖：pip3 install psycopg2-binary
"""
import argparse
import json
import math
import os
from datetime import datetime

import psycopg2
from psycopg2.extras import RealDictCursor


def haversine(lon1, lat1, lon2, lat2):
    la1, la2 = math.radians(lat1), math.radians(lat2)
    dlat = la2 - la1
    dlon = math.radians(lon2 - lon1)
    h = math.sin(dlat / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin(dlon / 2) ** 2
    return 6371.0088 * 2 * math.asin(math.sqrt(h))


def parse_time(text):
    try:
        return datetime.fromisoformat(text).timestamp()
    except Exception:
        return 0


def load_trail(args):
    conn = psycopg2.connect(host=args.db_host, port=args.db_port, dbname=args.db_name,
                            user=args.db_user, password=args.db_pass)
    try:
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                "SELECT cid, envehicleid, entime, extime, trailtype, trailpoints"
                " FROM jl_data01.zdata_trail_fitting WHERE envehicleid=%s"
                " ORDER BY extime DESC LIMIT 1", (args.plate,))
            row = cur.fetchone()
    finally:
        conn.close()
    if not row:
        raise SystemExit("未找到轨迹: " + args.plate)
    points = [json.loads(item) for item in row["trailpoints"]]
    return row, points


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--plate", required=True)
    parser.add_argument("--output", default="")
    parser.add_argument("--db-host", default=os.getenv("E2E_DB_HOST", "127.0.0.1"))
    parser.add_argument("--db-port", type=int, default=int(os.getenv("E2E_DB_PORT", "5432")))
    parser.add_argument("--db-name", default=os.getenv("E2E_DB_NAME", "car_monit_test"))
    parser.add_argument("--db-user", default=os.getenv("E2E_DB_USER", "car_monit"))
    parser.add_argument("--db-pass", default=os.getenv("E2E_DB_PASS", "car_monit"))
    args = parser.parse_args()

    row, points = load_trail(args)
    if not points:
        raise SystemExit("轨迹点为空")

    lons = [float(p["lon"]) for p in points]
    lats = [float(p["lat"]) for p in points]
    min_lon, max_lon = min(lons), max(lons)
    min_lat, max_lat = min(lats), max(lats)
    span_lon = max(max_lon - min_lon, 0.001)
    span_lat = max(max_lat - min_lat, 0.001)
    width, height, pad = 900, 520, 40

    def sx(lon):
        return pad + (lon - min_lon) / span_lon * (width - 2 * pad)

    def sy(lat):
        return height - pad - (lat - min_lat) / span_lat * (height - 2 * pad)

    svg_points = " ".join("%.1f,%.1f" % (sx(float(p["lon"])), sy(float(p["lat"]))) for p in points)
    svg_markers = []
    for i, p in enumerate(points):
        x, y = sx(float(p["lon"])), sy(float(p["lat"]))
        svg_markers.append(
            '<circle cx="%.1f" cy="%.1f" r="5" fill="#e74c3c" stroke="#fff" stroke-width="2"/>'
            '<text x="%.1f" y="%.1f" font-size="11" fill="#1f2d3d">%d</text>'
            % (x, y, x + 7, y - 7, i + 1))

    leaflet_points = ",".join("[%s,%s]" % (p["lat"], p["lon"]) for p in points)
    leaflet_markers = "\n".join(
        "L.circleMarker([%s,%s],{radius:6,color:'#fff',weight:2,fillColor:'#e74c3c',"
        "fillOpacity:1}).addTo(map).bindPopup('<b>%d. %s</b><br/>%s<br/>%s');"
        % (p["lat"], p["lon"], i + 1, p["stateType"], p["captureTime"], p.get("locationId", ""))
        for i, p in enumerate(points))

    total_km = sum(
        haversine(float(points[i - 1]["lon"]), float(points[i - 1]["lat"]),
                  float(points[i]["lon"]), float(points[i]["lat"]))
        for i in range(1, len(points)))
    duration = max(0, parse_time(points[-1]["captureTime"]) - parse_time(points[0]["captureTime"]))
    avg_speed = total_km / (duration / 3600) if duration > 0 else 0

    table_rows = "\n".join(
        "<tr><td>%d</td><td>%s</td><td>%s</td><td>%s</td><td>%s,%s</td></tr>"
        % (i + 1, p["captureTime"], p["stateType"], p.get("locationId", ""), p["lon"], p["lat"])
        for i, p in enumerate(points))

    html = """<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8"/>
<title>%(plate)s 轨迹还原</title>
<link rel="stylesheet" href="https://unpkg.com/leaflet@1.9.4/dist/leaflet.css"/>
<script src="https://unpkg.com/leaflet@1.9.4/dist/leaflet.js"></script>
<style>
body{margin:0;font-family:-apple-system,"PingFang SC","Microsoft YaHei",sans-serif;color:#1f2d3d;background:#f5f7fa}
header{padding:18px 26px;background:#0f2744;color:#fff}
header h1{margin:0;font-size:20px} header p{margin:6px 0 0;color:#b8c7d9;font-size:13px}
.cards{display:flex;gap:16px;padding:18px 26px}
.card{background:#fff;border-radius:10px;padding:14px 18px;box-shadow:0 2px 10px rgba(15,39,68,.08);min-width:120px}
.card b{display:block;font-size:22px;margin-top:6px;color:#0f2744}
.wrap{padding:0 26px 26px}
.panel{background:#fff;border-radius:10px;overflow:hidden;box-shadow:0 2px 10px rgba(15,39,68,.08);margin-bottom:16px}
.panel h2{margin:0;padding:12px 16px;font-size:14px;border-bottom:1px solid #edf1f5;background:#fafcff}
#map{height:520px}
svg{display:block;width:100%%;height:auto;background:linear-gradient(180deg,#eef5ff,#f8fbff)}
table{width:100%%;border-collapse:collapse;font-size:12px}
th,td{padding:8px 10px;border-bottom:1px solid #edf1f5;text-align:left}
th{background:#fafcff;color:#5b6b7f}
</style></head><body>
<header><h1>车辆轨迹还原 · %(plate)s</h1>
<p>轨迹 ID %(cid)s · 点位 %(count)d · 状态 %(type)s</p></header>
<div class="cards">
<div class="card">轨迹点<b>%(count)d</b></div>
<div class="card">总里程<b>%(km).1f km</b></div>
<div class="card">时长<b>%(minutes).0f min</b></div>
<div class="card">平均速度<b>%(speed).0f km/h</b></div>
</div>
<div class="wrap">
<div class="panel"><h2>交互地图（Leaflet / OpenStreetMap）</h2><div id="map"></div></div>
<div class="panel"><h2>离线路线预览（无网络也可查看）</h2>
<svg viewBox="0 0 %(width)d %(height)d" xmlns="http://www.w3.org/2000/svg">
<polyline points="%(svg_points)s" fill="none" stroke="#e74c3c" stroke-width="4"
 stroke-linecap="round" stroke-linejoin="round"/>
%(svg_markers)s
</svg></div>
<div class="panel"><h2>轨迹点明细</h2>
<table><thead><tr><th>#</th><th>时间</th><th>类型</th><th>设施</th><th>经纬度</th></tr></thead>
<tbody>%(rows)s</tbody></table></div>
</div>
<script>
var map=L.map('map');
L.tileLayer('https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png',{maxZoom:18,
 attribution:'&copy; OpenStreetMap'}).addTo(map);
var line=L.polyline([%(leaflet_points)s],{color:'#e74c3c',weight:5}).addTo(map);
%(leaflet_markers)s
map.fitBounds(line.getBounds(),{padding:[30,30]});
</script></body></html>""" % {
        "plate": row["envehicleid"],
        "cid": row["cid"],
        "count": len(points),
        "type": row["trailtype"],
        "km": total_km,
        "minutes": duration / 60,
        "speed": avg_speed,
        "width": width,
        "height": height,
        "svg_points": svg_points,
        "svg_markers": "\n".join(svg_markers),
        "leaflet_points": leaflet_points,
        "leaflet_markers": leaflet_markers,
        "rows": table_rows,
    }

    output = args.output or "runtime-logs/trail-%s.html" % args.plate
    os.makedirs(os.path.dirname(output) or ".", exist_ok=True)
    with open(output, "w", encoding="utf-8") as f:
        f.write(html)
    print("地图已生成: %s" % output)
    print("points=%d, km=%.2f, duration=%.1fmin, avg=%.1fkm/h"
          % (len(points), total_km, duration / 60, avg_speed))


if __name__ == "__main__":
    main()

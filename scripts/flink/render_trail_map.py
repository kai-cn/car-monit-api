#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 zdata_trail_fitting.trailpoints 渲染成可交互地图 + 离线 SVG 预览。

用法：
  python3 scripts/flink/render_trail_map.py --plate 赣A12345 \
      --output runtime-logs/trail-赣A12345.html
依赖：pip3 install psycopg2-binary
"""
import argparse
import html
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


def build_svg(points, width=900, height=520, pad=40):
    lons = [float(p["lon"]) for p in points]
    lats = [float(p["lat"]) for p in points]
    min_lon, max_lon = min(lons), max(lons)
    min_lat, max_lat = min(lats), max(lats)
    span_lon = max(max_lon - min_lon, 0.001)
    span_lat = max(max_lat - min_lat, 0.001)

    def sx(lon):
        return pad + (lon - min_lon) / span_lon * (width - 2 * pad)

    def sy(lat):
        return height - pad - (lat - min_lat) / span_lat * (height - 2 * pad)

    coords = [(sx(float(p["lon"])), sy(float(p["lat"]))) for p in points]
    polyline = " ".join("%.1f,%.1f" % (x, y) for x, y in coords)
    markers = []
    for index, (x, y) in enumerate(coords, start=1):
        markers.append('<circle cx="%.1f" cy="%.1f" r="10" fill="#e74c3c" stroke="#fff" stroke-width="2"/>'
                       '<text x="%.1f" y="%.1f" font-size="10" fill="#fff" text-anchor="middle"'
                       ' dominant-baseline="central">%d</text>' % (x, y, x, y + 0.5, index))
    return ('<svg viewBox="0 0 %d %d" xmlns="http://www.w3.org/2000/svg" '
            'style="width:100%%;height:auto;background:#f7f9fb;border-radius:8px">'
            '<polyline points="%s" fill="none" stroke="#e74c3c" stroke-width="4" '
            'stroke-linejoin="round" stroke-linecap="round"/>%s</svg>'
            % (width, height, polyline, "".join(markers)))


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
    total_km = sum(haversine(float(points[i - 1]["lon"]), float(points[i - 1]["lat"]),
                             float(points[i]["lon"]), float(points[i]["lat"]))
                   for i in range(1, len(points)))
    start_ts = parse_time(points[0]["captureTime"])
    end_ts = parse_time(points[-1]["captureTime"])
    duration_min = (end_ts - start_ts) / 60.0 if end_ts > start_ts else 0.0
    avg_kmh = total_km / (duration_min / 60.0) if duration_min > 0 else 0.0

    latlngs = [[float(p["lat"]), float(p["lon"])] for p in points]
    table_rows = []
    for index, point in enumerate(points, start=1):
        table_rows.append(
            "<tr><td>%d</td><td>%s</td><td>%s</td><td>%s</td><td>%.6f, %.6f</td></tr>"
            % (index, html.escape(str(point.get("captureTime"))),
               html.escape(str(point.get("stateType"))),
               html.escape(str(point.get("locationId") or point.get("locationCode"))),
               float(point["lon"]), float(point["lat"])))
    svg = build_svg(points)
    plate = html.escape(row["envehicleid"])
    title = "%s 轨迹还原" % plate

    page = """<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>{title}</title>
<link rel="stylesheet" href="https://unpkg.com/leaflet@1.9.4/dist/leaflet.css"/>
<style>
body{{margin:0;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"PingFang SC",sans-serif;background:#eef2f5;color:#1f2d3d}}
.banner{{background:#1f2d3d;color:#fff;padding:16px 24px}}
.banner h1{{margin:0 0 6px;font-size:22px}}
.banner .sub{{opacity:.8;font-size:13px}}
.wrap{{max-width:1180px;margin:0 auto;padding:18px}}
.summary{{display:flex;gap:18px;flex-wrap:wrap;margin-bottom:14px}}
.summary div{{background:#fff;border-radius:8px;padding:12px 18px;box-shadow:0 1px 3px rgba(0,0,0,.08);font-size:14px}}
.summary b{{display:block;font-size:20px;margin-top:4px}}
#map{{height:520px;border-radius:10px;overflow:hidden;box-shadow:0 1px 4px rgba(0,0,0,.15)}}
.panel{{background:#fff;border-radius:10px;padding:16px;margin-top:18px;box-shadow:0 1px 4px rgba(0,0,0,.08)}}
table{{border-collapse:collapse;width:100%;font-size:13px}}
th,td{{border-bottom:1px solid #e6ebf0;padding:7px 8px;text-align:left}}
th{{background:#f5f8fa}}
</style></head>
<body>
<div class="banner"><h1>车辆轨迹还原 · {plate}</h1>
<div class="sub">轨迹 ID {cid} · 点位 {count} · 状态 {trailtype}</div></div>
<div class="wrap">
<div class="summary">
<div>轨迹点<b>{count}</b></div><div>总里程<b>{km:.1f} km</b></div>
<div>时长<b>{minutes:.0f} min</b></div><div>平均速度<b>{speed:.0f} km/h</b></div>
</div>
<div id="map"></div>
<div class="panel"><h3>离线路线预览（无网络也可查看）</h3>{svg}</div>
<div class="panel"><h3>轨迹点明细</h3><table>
<thead><tr><th>#</th><th>时间</th><th>类型</th><th>位置</th><th>经纬度</th></tr></thead>
<tbody>{rows}</tbody></table></div>
</div>
<script src="https://unpkg.com/leaflet@1.9.4/dist/leaflet.js"></script>
<script>
var points = {latlngs};
var map = L.map('map');
L.tileLayer('https://{{s}}.tile.openstreetmap.org/{{z}}/{{x}}/{{y}}.png', {{
  maxZoom: 18, attribution: '© OpenStreetMap'
}}).addTo(map);
var line = L.polyline(points, {{color: '#e74c3c', weight: 5, opacity: .9}}).addTo(map);
for (var i = 0; i < points.length; i++) {{
  L.marker(points[i]).addTo(map).bindPopup('#' + (i + 1) + ' ' + points[i][0] + ',' + points[i][1]);
}}
map.fitBounds(line.getBounds(), {{padding: [24, 24]}});
</script></body></html>""".format(title=title, plate=plate, cid=html.escape(str(row["cid"])),
                                  count=len(points), trailtype=row["trailtype"],
                                  km=total_km, minutes=duration_min, speed=avg_kmh,
                                  svg=svg, rows="".join(table_rows), latlngs=json.dumps(latlngs))

    output = args.output or "runtime-logs/trail-map.html"
    os.makedirs(os.path.dirname(output) or ".", exist_ok=True)
    with open(output, "w", encoding="utf-8") as writer:
        writer.write(page)
    print("地图已生成: %s" % output)
    print("points=%d, km=%.2f, duration=%.1fmin, avg=%.1fkm/h"
          % (len(points), total_km, duration_min, avg_kmh))


if __name__ == "__main__":
    main()

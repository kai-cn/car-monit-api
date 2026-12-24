#!/usr/bin/env python3
"""本地路网最短路径 API 桩：与 RoadPathApi POST /api/routes/query 契约一致，供 backend 计算 raodTrailList.paths。"""
import json, time, os
BASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NET = json.load(open(os.path.join(BASE, 'network.json'), encoding='utf-8'))
LOOKUP = {}
for t in NET['tolls']:
    for k in ('code', 'ip'):
        if t.get(k):
            LOOKUP[str(t[k])] = (float(t['lon']), float(t['lat']))
for g in NET['gantries']:
    for k in ('code', 'ip'):
        if g.get(k):
            LOOKUP[str(g[k])] = (float(g['lon']), float(g['lat']))

STATS = {'requests': 0, 'resolved_nodes': 0, 'missing_nodes': 0, 'total_points': 0}

class H(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass
    def do_GET(self):
        body = json.dumps({'ok': True, 'stats': STATS}).encode()
        self.send_response(200); self.send_header('Content-Type', 'application/json'); self.end_headers()
        self.wfile.write(body)
    def do_POST(self):
        length = int(self.headers.get('Content-Length', '0'))
        try:
            req = json.loads(self.rfile.read(length).decode('utf-8') or '{}')
        except Exception:
            req = {}
        node_ids = [str(x) for x in req.get('nodeIds', [])]
        coords = []
        for nid in node_ids:
            c = LOOKUP.get(nid)
            if c is None:
                STATS['missing_nodes'] += 1
            else:
                coords.append((nid, c))
                STATS['resolved_nodes'] += 1
        route_points = []
        for i, (_, c) in enumerate(coords):
            if i == 0:
                route_points.append([round(c[0], 6), round(c[1], 6)])
            else:
                prev = coords[i-1][1]
                for s in range(1, 11):
                    f = s / 10.0
                    route_points.append([round(prev[0] + (c[0]-prev[0])*f, 6), round(prev[1] + (c[1]-prev[1])*f, 6)])
        STATS['requests'] += 1
        STATS['total_points'] += len(route_points)
        # 落盘每个请求的诊断（可证明 nodeIds 与返回坐标数）
        with open(os.path.join(BASE, 'roadpath-requests.log'), 'a', encoding='utf-8') as f:
            f.write(json.dumps({'ts': round(time.time(),3), 'nodeIds': node_ids, 'knownNodes': len(coords), 'routePoints': len(route_points)}, ensure_ascii=False) + '\n')
        payload = {
            'success': True,
            'data': {'data': [{'segmentRoutes': [{'routePoints': route_points}], 'pathIndex': 0}]}
        }
        body = json.dumps(payload).encode('utf-8')
        self.send_response(200); self.send_header('Content-Type', 'application/json'); self.end_headers()
        self.wfile.write(body)

if __name__ == '__main__':
    ThreadingHTTPServer(('127.0.0.1', 18080), H).serve_forever()

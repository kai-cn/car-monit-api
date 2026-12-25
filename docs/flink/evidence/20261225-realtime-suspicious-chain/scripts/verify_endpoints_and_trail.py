#!/usr/bin/env python3
"""验证 changeTrailInfo 设备名、可疑车列表与大屏预警接口数据（WSL 内运行，输出 JSON 证据）。"""
import json, subprocess, urllib.request, urllib.parse

OUT = "/mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-realtime-suspicious-chain/verify-endpoints.json"

def http(method, url, body=None, headers=None, timeout=120):
    data = None
    hdrs = dict(headers or {})
    if body is not None:
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        hdrs.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, data=data, headers=hdrs, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        raw = r.read().decode("utf-8")
        return r.status, json.loads(raw) if raw else None

def redis_get(key):
    return subprocess.check_output(["docker", "exec", "redis-single", "redis-cli", "--raw", "GET", key]).decode().strip().strip('"')

# 1) backend 登录
_, cap = http("GET", "http://127.0.0.1:9989/captchaImage")
code = redis_get("captcha_codes:" + cap["uuid"])
_, login = http("POST", "http://127.0.0.1:9989/login", {
    "username": "admin", "password": "Admin@2025-", "code": code, "uuid": cap["uuid"]
})
if "token" not in login:
    raise RuntimeError("backend login failed: " + json.dumps(login, ensure_ascii=False) + " uuid=" + cap.get("uuid", ""))
token = login["token"]
auth = {"Authorization": "Bearer " + token}

# 2) changeTrailInfo 前 listByCarByTime
_, lst = http("GET", "http://127.0.0.1:9989/manager/cartrackinfo/listByCarByTime?plateKey=" + urllib.parse.quote("浙FFBN8N") + "&pageNum=1&pageSize=10", headers=auth)
row = lst["rows"][0]
fake_before = [p.get("devName") for p in (row.get("trailList") or []) if "gantrycapture" in str(p.get("devName")) or "gantrycapture" in str(p.get("locationCode"))]
_, chg = http("PUT", "http://127.0.0.1:9989/manager/cartrackinfo/changeTrailInfo", row, headers=auth, timeout=60)
cd = chg.get("data") or {}
tl = cd.get("trailList") or []
fake_devnames = [p.get("devName") for p in tl if "gantrycapture" in str(p.get("devName")) or "gantrycapture" in str(p.get("locationCode"))]
blank_devnames = [i for i, p in enumerate(tl) if not p.get("devName")]
gantry_names = [p.get("devName") for p in tl if p.get("stateType") in ("GantryCapture", "FeeRecord")]

# 3) 刷新实时 Redis 与 backend 车辆/预警（用新解析的轨迹点）
http("GET", "http://127.0.0.1:9902/base/sysutilTest/syncCurrentTrack")
http("POST", "http://127.0.0.1:9989/manager/busstest/syncCurrentTrack", headers=auth)

# 4) 回灌 car_warning_info -> ES car-warning（支持 carmonit schema）
env = {}
for line in open("/srv/env/wsl-prod.env"):
    line = line.strip()
    if "=" in line and not line.startswith("#"):
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip().strip('"').strip("'")
itok = env.get("TRAFFIC_INTERNAL_TOKEN") or env.get("TRAFFIC_API_INTERNAL_TOKEN") or ""
bf_url = ("http://127.0.0.1:9902/api/v3/sync/car-warning/backfill?"
          + urllib.parse.urlencode({"startTime": "2025-10-01 00:00:00", "endTime": "2026-12-26 00:00:00", "limit": 5000}))
bf_status, bf = http("POST", bf_url, headers={"X-Internal-Token": itok}, timeout=120)
# refresh_interval=5s，主动 refresh 确保查询前已可见
http("POST", "http://127.0.0.1:9200/car-warning/_refresh")

# 5) bigScreen/carWarning（记录 X-Data-Source / X-Degrade 以区分 ES 与 Redis 快照降级）
def http_with_headers(method, url, headers=None):
    req = urllib.request.Request(url, headers=headers or {}, method=method)
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.status, dict(r.headers), json.loads(r.read().decode("utf-8") or "null")

cw_http_status, cw_headers, cw = http_with_headers("GET",
    "http://127.0.0.1:9989/manager/bigScreen/carWarning?sectionCode=&type=&code=&escapedType=&carNoQuery=", auth)
_, cw_by_plate = http("GET", "http://127.0.0.1:9989/manager/bigScreen/carWarning?carNoQuery=" + urllib.parse.quote("浙FFBN8N"), headers=auth)

# 6) suspicious/list
_, sl = http("GET", "http://127.0.0.1:9989/manager/suspicious/list?pageNum=1&pageSize=10", headers=auth)
srows = sl.get("rows") or []

summary = {
    "changeTrailInfo": {
        "code": chg.get("code"),
        "trailListCount": len(tl),
        "fakeBeforeInList": fake_before,
        "fakeDevNamesAfter": fake_devnames,
        "blankDevNameCount": len(blank_devnames),
        "gantryDeviceNames": gantry_names,
        "raodTrailListCount": len(cd.get("raodTrailList") or []),
    },
    "carWarningBackfill": {"httpStatus": bf_status, "response": bf},
    "bigScreenCarWarning": {
        "httpStatus": cw_http_status,
        "code": cw.get("code"),
        "dataSourceHeader": cw_headers.get("X-Data-Source") or cw_headers.get("x-data-source"),
        "degradeHeader": cw_headers.get("X-Degrade") or cw_headers.get("x-degrade"),
        "count": len(cw.get("data") or []),
        "plateColorNonNullCount": sum(1 for r in (cw.get("data") or []) if r.get("plateColor") is not None),
        "sample": [
            {k: r.get(k) for k in ("carNo", "gantrytStation", "gantryTime", "plateColor", "plateColorName", "escapedType")}
            for r in (cw.get("data") or [])[:5]
        ],
    },
    "bigScreenCarWarningByPlate": {
        "code": cw_by_plate.get("code"),
        "count": len(cw_by_plate.get("data") or []),
        "plates": sorted({str(r.get("carNo")) for r in (cw_by_plate.get("data") or [])}),
    },
    "suspiciousList": {
        "code": sl.get("code"),
        "total": sl.get("total"),
        "rowsCount": len(srows),
        "emptyCarNoRows": sum(1 for r in srows if not r.get("carNo")),
        "sample": [
            {k: r.get(k) for k in ("carNo", "carType", "escapedType", "inStation", "outStation", "gantrytStation", "outTime")}
            for r in srows[:5]
        ],
    },
}
with open(OUT, "w", encoding="utf-8") as f:
    json.dump(summary, f, ensure_ascii=False, indent=2)
print(json.dumps(summary, ensure_ascii=False, indent=2))

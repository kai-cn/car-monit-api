#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""在 WSL 内执行：部署 API -> 清旧 car_uspicious -> syncSuspiciousCar1 -> separateSnapshotFlowTimeList -> 触发 backend job 113 -> 落库统计"""
import json
import os
import subprocess
import sys
import time
import urllib.request
from collections import Counter

EV = "/mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-suspicious-fields-sections"
ENV = dict(os.environ, PGPASSWORD="pg-test-2026")


def psql(sql):
    r = subprocess.run(["psql", "-h", "127.0.0.1", "-p", "5433", "-U", "postgres", "-d", "traffic", "-At", "-c", sql],
                       env=ENV, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(r.stderr)
    return r.stdout.strip()


def redis_cli(*args):
    r = subprocess.run(["docker", "exec", "redis-single", "redis-cli"] + list(args), capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(r.stderr)
    return r.stdout.strip()


def http(method, url, body=None, headers=None, timeout=300):
    data = None
    hdrs = dict(headers or {})
    if body is not None:
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        hdrs.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, data=data, headers=hdrs, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read().decode("utf-8")
        return resp.status, (json.loads(raw) if raw else None)


report = {}

# 1. 部署 API（复用已验证脚本）
print("== deploy API ==", flush=True)
r = subprocess.run(["bash", "/mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-realtime-suspicious-chain/scripts/wsl_deploy_api_only.sh"],
                   capture_output=True, text=True, timeout=240)
print(r.stdout, r.stderr, flush=True)
if r.returncode != 0:
    sys.exit("API deploy failed")
report["api_deploy"] = r.stdout.strip()

# 2. 清理旧的今日 car_uspicious 缓存（记录清理前数量）
report["old_car_uspicious_keys_deleted"] = redis_cli("EVAL", "local ks=redis.call('keys',ARGV[1]); local n=0; for i,k in ipairs(ks) do redis.call('del',k); n=n+1; end; return n;", "0", "car_uspicious*")
# 确保旧的 js_car_snapshot / js_car_reerecords 也不残留
redis_cli("EVAL", "local ks=redis.call('keys',ARGV[1]); for i,k in ipairs(ks) do redis.call('del',k); end; return #ks;", "0", "js_car_snapshot*")
redis_cli("EVAL", "local ks=redis.call('keys',ARGV[1]); for i,k in ipairs(ks) do redis.call('del',k); end; return #ks;", "0", "js_car_reerecords*")

orig_time = redis_cli("--raw", "GET", "sys_config:syncSuspiciousCar_time")
redis_cli("SET", "sys_config:syncSuspiciousCar_time", '"0"')

try:
    st, _ = http("GET", "http://127.0.0.1:9902/base/sysutilTest/syncSuspiciousCar1", timeout=60)
    print("syncSuspiciousCar1 http=", st, flush=True)
    prev = -1
    stable = 0
    for i in range(60):
        time.sleep(3)
        counts = redis_cli("EVAL", "local a=#redis.call('keys','js_car_snapshot*'); local b=#redis.call('keys','js_car_reerecords*'); return {a,b};", "0")
        snap, fee = [int(x) for x in counts.splitlines()[:2]]
        print(f"  t={(i+1)*3}s snapshot_keys={snap} fee_keys={fee}", flush=True)
        total = snap + fee
        if snap > 100 and total == prev:
            stable += 1
            if stable >= 4:
                break
        else:
            stable = 0
        prev = total
    report["redis_snapshot_fee_keys_after_sync"] = prev
finally:
    if orig_time and orig_time != "(nil)":
        redis_cli("SET", "sys_config:syncSuspiciousCar_time", orig_time)

print("== trigger separateSnapshotFlowTimeList ==", flush=True)
st, _ = http("GET", "http://127.0.0.1:9902/base/sysutilTest/separateSnapshotFlowTimeList", timeout=300)
print("separateSnapshotFlowTimeList http=", st, flush=True)

# 统计 Redis 中 car_uspicious key 数量（单值返回，稳定可解析）
usp_redis_keys = int(redis_cli("EVAL", "return #redis.call('keys', ARGV[1]);", "0", "car_uspicious*") or "0")
report["redis_uspicious_keys"] = usp_redis_keys
print("redis car_uspicious keys =", usp_redis_keys, flush=True)

# 触发 backend job 113
_, cap = http("GET", "http://127.0.0.1:9989/captchaImage")
code = redis_cli("--raw", "GET", "captcha_codes:" + cap["uuid"]).strip('"')
_, login = http("POST", "http://127.0.0.1:9989/login", {"username": "admin", "password": "Admin@2025-", "code": code, "uuid": cap["uuid"]})
token = login["token"]
auth = {"Authorization": "Bearer " + token}
st, jr = http("PUT", "http://127.0.0.1:9989/monitor/job/run", {"jobId": 113, "jobGroup": "SYSTEM"}, headers=auth)
print("job run 113 resp:", jr, flush=True)
report["job_113_response"] = jr

before_today = int(psql("select count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26'") or "0")
prev = -1
stable = 0
for i in range(40):
    time.sleep(3)
    cur = int(psql("select count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26'") or "0")
    print(f"db poll t={(i+1)*3}s today_in_time_rows={cur}", flush=True)
    if cur > before_today and cur == prev:
        stable += 1
        if stable >= 3:
            break
    else:
        stable = 0
    prev = cur

after_today = int(psql("select count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26'") or "0")
report["db_in_time_today_before_after"] = [before_today, after_today]
report["db_in_time_today_by_escaped_type"] = psql("select escaped_type||'='||count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' group by escaped_type order by count(*) desc").splitlines()
report["db_in_time_today_by_plate_color"] = psql("select plate_color||'='||count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' group by plate_color order by count(*) desc").splitlines()
report["db_in_time_today_unknown_type"] = int(psql("select count(*) from carmonit.car_suspicious where del_flag='0' and in_time >= '2026-12-25' and in_time < '2026-12-26' and (car_type='99' or car_vehicle='99' or car_num is null or pass_type is null or gantryt_station ~ '^[A-Z]' or out_gantryt_station ~ '^[A-Z]')") or "0")

with open(os.path.join(EV, "chain-run-result.json"), "w", encoding="utf-8") as f:
    json.dump(report, f, ensure_ascii=False, indent=2)
print(json.dumps(report, ensure_ascii=False, indent=2), flush=True)

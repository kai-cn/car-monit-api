#!/usr/bin/env python3
"""按序手动触发 api / backend 定时任务，用于可疑车链路联调与回归验证。

用法示例：
  python scripts/trigger_scheduled_tasks.py                    # 跑 api 全链路（默认 127.0.0.1:9902）
  python scripts/trigger_scheduled_tasks.py --api http://host:9902
  python scripts/trigger_scheduled_tasks.py --only suspicious   # 只跑可疑车链路
  python scripts/trigger_scheduled_tasks.py --only base,track   # 只跑基础信息+轨迹
  python scripts/trigger_scheduled_tasks.py --backend-token TOKEN --backend-job-id 1 --backend-job-group DEFAULT

注意：
  - api 侧 /base/sysutilTest/** 无需鉴权（SecurityConfig anyRequest().permitAll()）。
  - backend 侧 /monitor/job/run、/manager/busstest/syncCurrentTrack 需登录态 Bearer token。
  - backend 侧 /manager/suspicious/syncSuspiciousCarTask 由 api 的 syncSuspiciousCarDB 带 HMAC 签名调用，
    两侧需配置相同的 SUSPICIOUS_SYNC_SECRET，不要手工直接调用。
  - 分片任务通过线程池异步执行，脚本在各分片提交后等待 --shard-wait 秒再进入对比/推送阶段。
"""

import argparse
import json
import sys
import time
import urllib.error
import urllib.request

API_PREFIX = "/base/sysutilTest"


def call(method, url, token=None, body=None, timeout=120):
    headers = {"Accept": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    start = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            text = resp.read().decode("utf-8", errors="replace")
            status = resp.status
    except urllib.error.HTTPError as e:
        text = e.read().decode("utf-8", errors="replace")
        status = e.code
    except Exception as e:  # noqa: BLE001
        print("  [ERROR] {} {} -> {}".format(method, url, e), flush=True)
        return False
    elapsed = time.time() - start
    preview = text.strip().replace("\n", " ")[:200]
    ok = 200 <= status < 300
    flag = "OK" if ok else "HTTP {}".format(status)
    print("  [{}] {} {} ({:.2f}s){}".format(flag, method, url, elapsed, (" | " + preview) if preview else ""), flush=True)
    return ok


def run_api_sequence(api, only, shard_wait):
    groups = {"base", "track", "suspicious"}
    if only:
        groups = set(only)

    def want(g):
        return g in groups

    all_ok = True

    if want("base"):
        print("\n[1/4] 基础信息缓存（门架/收费站/路段/IP/位置/服务区）", flush=True)
        all_ok &= call("GET", api + API_PREFIX + "/syncBaseInfo")

    if want("track"):
        print("\n[2/4] 实时轨迹", flush=True)
        all_ok &= call("GET", api + API_PREFIX + "/syncCurrentTrack")
        print("\n[3/4] 历史轨迹", flush=True)
        all_ok &= call("GET", api + API_PREFIX + "/syncHistroyTrack")

    if want("suspicious"):
        print("\n[4/4] 可疑车链路（分片 1..100 -> 对比 -> 推送 backend）", flush=True)
        for i in range(1, 11):
            all_ok &= call("GET", api + API_PREFIX + "/syncSuspiciousCar{}".format(i))
        print("  -- 等待 {}s 让异步分片完成 --".format(shard_wait), flush=True)
        time.sleep(shard_wait)
        all_ok &= call("GET", api + API_PREFIX + "/separateSnapshotFlowTimeList")
        all_ok &= call("GET", api + API_PREFIX + "/syncSuspiciousCarDB")

    return all_ok


def run_backend_sequence(backend, token, job_id, job_group):
    if not token:
        print("\n[backend] 未提供 --backend-token，跳过 backend 手动触发", flush=True)
        return True
    print("\n[backend] 手动触发", flush=True)
    ok = True
    ok &= call("POST", backend + "/manager/busstest/syncCurrentTrack", token=token)
    if job_id is not None:
        ok &= call(
            "PUT",
            backend + "/monitor/job/run",
            token=token,
            body={"jobId": job_id, "jobGroup": job_group or "DEFAULT"},
        )
    return ok


def main():
    p = argparse.ArgumentParser(description="按序手动触发 api/backend 定时任务")
    p.add_argument("--api", default="http://127.0.0.1:9902", help="api 基址，默认 http://127.0.0.1:9902")
    p.add_argument("--backend", default="http://127.0.0.1:9989", help="backend 基址，默认 http://127.0.0.1:9989")
    p.add_argument("--only", help="仅运行指定分组，逗号分隔：base,track,suspicious（默认全部）")
    p.add_argument("--shard-wait", type=int, default=10, help="分片提交后等待秒数，默认 10")
    p.add_argument("--backend-token", help="backend 登录态 Bearer token")
    p.add_argument("--backend-job-id", type=int, help=" backend /monitor/job/run 的 jobId")
    p.add_argument("--backend-job-group", default="DEFAULT", help="backend /monitor/job/run 的 jobGroup")
    args = p.parse_args()

    only = [s.strip() for s in args.only.split(",")] if args.only else None
    if only and any(s not in {"base", "track", "suspicious"} for s in only):
        p.error("--only 仅支持 base,track,suspicious")

    print("=== api 按序触发开始 ===", flush=True)
    ok = run_api_sequence(args.api.rstrip("/"), only, args.shard_wait)
    ok &= run_backend_sequence(args.backend.rstrip("/"), args.backend_token, args.backend_job_id, args.backend_job_group)
    print("\n=== 完成：{} ===".format("全部成功" if ok else "存在失败步骤，请检查日志"), flush=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

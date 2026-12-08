#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
HTTP 接口压测（stdlib，无第三方依赖）。

用于 car-monit-api 的流水/轨迹查询接口，例如：
  python3 scripts/load-test-api.py \
    --url 'http://127.0.0.1:8088/base/snapshotflow/list?pageNum=1&pageSize=20&platenumber=%E8%B5%A3A1234' \
    --concurrency 8 --duration 60

说明：本沙箱 4 GiB 内存未同时启动 ES + pro-business-api，因此本脚本只作为
可在 API 环境直接执行的压测工具；本轮实测的是 query-perf.sh 的 SQL 层等价查询。
"""
import argparse
import json
import statistics
import threading
import time
import urllib.error
import urllib.request

LAT = []
STATUS = {}
LOCK = threading.Lock()


def worker(url, deadline, timeout):
    while time.time() < deadline:
        start = time.perf_counter()
        code = 0
        try:
            with urllib.request.urlopen(url, timeout=timeout) as resp:
                resp.read(1024)
                code = resp.status
        except urllib.error.HTTPError as e:
            code = e.code
        except Exception:
            code = -1
        elapsed = (time.perf_counter() - start) * 1000
        with LOCK:
            LAT.append(elapsed)
            STATUS[code] = STATUS.get(code, 0) + 1


def pct(values, p):
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, int(len(ordered) * p / 100))
    return ordered[idx]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--concurrency", type=int, default=8)
    ap.add_argument("--duration", type=int, default=60)
    ap.add_argument("--timeout", type=float, default=10.0)
    ap.add_argument("--out", default="")
    args = ap.parse_args()

    deadline = time.time() + args.duration
    threads = [threading.Thread(target=worker, args=(args.url, deadline, args.timeout))
               for _ in range(args.concurrency)]
    started = time.time()
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    wall = max(0.001, time.time() - started)

    result = {
        "url": args.url,
        "concurrency": args.concurrency,
        "duration_s": round(wall, 2),
        "requests": len(LAT),
        "qps": round(len(LAT) / wall, 1),
        "p50_ms": round(pct(LAT, 50), 1),
        "p95_ms": round(pct(LAT, 95), 1),
        "p99_ms": round(pct(LAT, 99), 1),
        "max_ms": round(max(LAT) if LAT else 0, 1),
        "status": STATUS,
    }
    text = json.dumps(result, ensure_ascii=False, indent=2)
    print(text)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as f:
            f.write(text + "\n")


if __name__ == "__main__":
    main()

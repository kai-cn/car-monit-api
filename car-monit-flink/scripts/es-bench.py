#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""ES bulk 索引吞吐基准（组件级，隔离 Flink/Kafka/PG 的影响）。

用途：在同一台机器、同一份文档、同一份索引模板下，对比
      elasticsearch 8.11.3 与 9.5.7 的 bulk 索引吞吐。

口径：
  * 文档来自 PG19 的真实轨迹行（json_build_object 导出），每条 ~15 KB；
  * 每轮 DROP 索引 → 按 deploy/es/v2-trail-fitting.json 模板建索引 → 分批 _bulk；
  * 批大小 500，refresh=false，索引完成后 _count 校验；
  * 记录：docs、总耗时、docs/s、失败条目数。

用法：
  python3 scripts/es-bench.py --url http://127.0.0.1:9200 --docs 5000 --reps 3 \
      --out docs/flink/evidence/20261209-upgrade/es/8.11.3.csv
"""
import argparse
import csv
import json
import os
import sys
import time

import requests

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEMPLATE = os.path.join(ROOT, "deploy", "es", "v2-trail-fitting.json")
INDEX = "trail-bench"


def load_docs(path, count):
    rows = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    docs = []
    i = 0
    while len(docs) < count:
        d = dict(rows[i % len(rows)])
        d["cid"] = "%s-%05d" % (d.get("cid", "x")[:24], i)
        docs.append(d)
        i += 1
    return docs


def wait_es(url, timeout=180):
    t0 = time.time()
    while time.time() - t0 < timeout:
        try:
            r = requests.get(url + "/", timeout=3)
            if r.status_code == 200:
                return r.json()
        except Exception:
            pass
        time.sleep(2)
    raise RuntimeError("ES 未就绪: " + url)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:9200")
    ap.add_argument("--docs-file", default="/workspace/work/bench-upgrade/es/base.jsonl")
    ap.add_argument("--docs", type=int, default=5000)
    ap.add_argument("--batch", type=int, default=500)
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--label", default="es")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    info = wait_es(args.url)
    version = info["version"]["number"]
    docs = load_docs(args.docs_file, args.docs)
    os.makedirs(os.path.dirname(args.out), exist_ok=True)

    with open(TEMPLATE, encoding="utf-8") as f:
        template = json.load(f)
    tpl_name = "trail-bench-tpl"

    with open(args.out, "w", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh)
        w.writerow(["ts", "label", "es_version", "rep", "docs", "seconds", "docs_per_sec", "bulk_errors", "indexed"])
        for rep in range(1, args.reps + 1):
            requests.delete("%s/_index_template/%s" % (args.url, tpl_name), timeout=10)
            requests.delete("%s/%s" % (args.url, INDEX), timeout=30)
            tpl = dict(template)
            tpl["index_patterns"] = [INDEX]
            tpl["priority"] = 500
            r = requests.put("%s/_index_template/%s" % (args.url, tpl_name), json=tpl, timeout=30)
            r.raise_for_status()
            r = requests.put("%s/%s" % (args.url, INDEX), timeout=30)
            r.raise_for_status()

            t0 = time.time()
            errors = 0
            for i in range(0, len(docs), args.batch):
                chunk = docs[i:i + args.batch]
                lines = []
                for d in chunk:
                    lines.append(json.dumps({"index": {"_index": INDEX, "_id": d["cid"]}}))
                    lines.append(json.dumps(d, ensure_ascii=False))
                body = "\n".join(lines) + "\n"
                resp = requests.post(args.url + "/_bulk?refresh=false",
                                     data=body.encode("utf-8"),
                                     headers={"Content-Type": "application/x-ndjson"}, timeout=120)
                resp.raise_for_status()
                if resp.json().get("errors"):
                    errors += 1
            secs = time.time() - t0
            requests.post("%s/%s/_refresh" % (args.url, INDEX), timeout=60)
            cnt = requests.get("%s/%s/_count" % (args.url, INDEX), timeout=30).json()["count"]
            rate = len(docs) / secs if secs > 0 else 0
            w.writerow([time.strftime("%Y-%m-%dT%H:%M:%S%z"), args.label, version, rep,
                        len(docs), round(secs, 3), int(rate), errors, cnt])
            fh.flush()
            print("rep %d: %d docs in %.2fs = %d docs/s (errors=%d, indexed=%d)"
                  % (rep, len(docs), secs, rate, errors, cnt))


if __name__ == "__main__":
    sys.exit(main())

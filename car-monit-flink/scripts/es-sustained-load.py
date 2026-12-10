#!/usr/bin/env python3
"""持续 bulk 写入 ES：给定时长内以最大速率循环灌 500 条/批，统计总吞吐。
用途：在跑主链路基准的同时制造 ES 侧持续负载（共存压测）。"""
import argparse
import json
import time
import urllib.request

p = argparse.ArgumentParser()
p.add_argument("--url", default="http://127.0.0.1:9200")
p.add_argument("--docs-file", required=True)
p.add_argument("--seconds", type=int, default=180)
p.add_argument("--batch", type=int, default=500)
p.add_argument("--index", default="coexist-load")
p.add_argument("--out", required=True)
a = p.parse_args()

docs = [json.loads(l) for l in open(a.docs_file, encoding="utf-8") if l.strip()]
print(f"docs pool={len(docs)}", flush=True)

req = urllib.request.Request(f"{a.url}/{a.index}", method="DELETE")
try:
    urllib.request.urlopen(req, timeout=10)
except Exception:
    pass
urllib.request.urlopen(urllib.request.Request(
    f"{a.url}/{a.index}", method="PUT",
    data=json.dumps({"settings": {"number_of_shards": 1, "number_of_replicas": 0}}).encode(),
    headers={"Content-Type": "application/json"}), timeout=30).read()

sent = 0
errors = 0
t0 = time.time()
while time.time() - t0 < a.seconds:
    body = []
    for i in range(a.batch):
        doc = docs[(sent + i) % len(docs)]
        body.append(json.dumps({"index": {"_index": a.index, "_id": f"co-{sent + i}"}}))
        body.append(json.dumps(doc, ensure_ascii=False))
    payload = ("\n".join(body) + "\n").encode()
    r = urllib.request.urlopen(urllib.request.Request(
        f"{a.url}/_bulk", data=payload,
        headers={"Content-Type": "application/x-ndjson"}), timeout=120).read()
    res = json.loads(r)
    errors += sum(1 for it in res.get("items", []) if it["index"].get("error"))
    sent += a.batch
    if sent % 5000 == 0:
        el = time.time() - t0
        print(f"  {sent} docs, {sent/el:.0f} docs/s", flush=True)

el = time.time() - t0
with open(a.out, "w", encoding="utf-8") as f:
    f.write("docs,seconds,docs_per_sec,errors\n")
    f.write(f"{sent},{el:.2f},{sent/el:.0f},{errors}\n")
print(f"TOTAL {sent} docs in {el:.1f}s = {sent/el:.0f} docs/s, errors={errors}")

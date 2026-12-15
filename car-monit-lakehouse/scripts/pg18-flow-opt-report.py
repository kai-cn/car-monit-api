#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""汇总 pg18-flow-opt.py 的证据 CSV，输出 markdown 对比表。"""
import csv
import pathlib
import re
import sys

TABLES = ["gantry", "provcapture", "station", "fee_records", "enter", "exit", "weight", "cxzt", "trail", "outbox", "archive"]
TITLES = {
    "gantry": "门架抓拍", "provcapture": "省界抓拍", "station": "收费站抓拍",
    "fee_records": "收费流水", "enter": "入口流水", "exit": "出口流水",
    "weight": "省界称重", "cxzt": "服务区流水", "trail": "轨迹聚合",
    "outbox": "ES Outbox", "archive": "原始归档",
}


def read_csv(p):
    if not p.exists():
        return []
    with open(p, newline="") as f:
        rows = list(csv.reader(f))
    if not rows:
        return []
    head = rows[0]
    if head and head[0] in ("table", "schema", "rows") and not head[0].isdigit():
        return [dict(zip(head, r)) for r in rows[1:]]
    return rows


def bench_row(out, rows, t, m):
    p = out / f"bench-{rows}-{t}-{m}.csv"
    if not p.exists():
        return None
    r = read_csv(p)[0]
    if isinstance(r, dict):
        return r
    return dict(zip(["rows", "table", "mode", "rep", "sec", "rps", "heap", "idx", "total", "bpr", "wal"], r))


def main():
    out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "docs/flink/evidence/20261216-flow-opt")
    rows = int(sys.argv[2]) if len(sys.argv) > 2 else 25000000
    print("| 表 | 模式 | COPY 秒 | 行/s | heap MiB | idx MiB | total MiB | B/行 | WAL MiB | 索引构建 s |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for t in TABLES:
        for m in ("legacy", "opt"):
            r = bench_row(out, rows, t, m)
            if not r:
                continue
            log = out / f"bench-{rows}-{t}-{m}.log"
            ib = "?"
            if log.exists():
                m2 = re.search(r"索引构建 ([0-9.]+)s", log.read_text())
                if m2:
                    ib = "%.1f" % float(m2.group(1))
            print("| %s | %s | %.1f | %s | %.1f | %.1f | %.1f | %s | %.1f | %s |" % (
                TITLES[t], m, float(r["sec"]), r["rps"],
                int(r["heap"]) / 1048576, int(r["idx"]) / 1048576, int(r["total"]) / 1048576,
                r["bpr"], int(r["wal"]) / 1048576, ib))
    print()
    print("查询（冷/热，秒）：")
    print("| 表 | 查询 | legacy 冷 | legacy 热 | opt 冷 | opt 热 | 冷态加速 |")
    print("|---|---|---:|---:|---:|---:|---:|")
    for t in TABLES:
        q = {}
        for m in ("legacy", "opt"):
            for r in read_csv(out / f"queries-{rows}-{t}-{m}.csv"):
                q.setdefault(r["query"], {}).setdefault(m, {})[r["pass"]] = float(r["seconds"])
        for label, d in q.items():
            if "legacy" not in d or "opt" not in d:
                continue
            l1, l2 = d["legacy"].get("1", 0), d["legacy"].get("2", 0)
            o1, o2 = d["opt"].get("1", 0), d["opt"].get("2", 0)
            sp = ("%.2f×" % (l1 / o1)) if o1 > 0 else "-"
            print("| %s | %s | %.4f | %.4f | %.4f | %.4f | %s |" % (TITLES[t], label, l1, l2, o1, o2, sp))


if __name__ == "__main__":
    main()

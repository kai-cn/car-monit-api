#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""汇总 20261217-flow-opt2 证据，并与 20261216-flow-opt（第十三轮 opt）对比。

用法：python3 pg18-flow-opt2-report.py [out_dir] [base_dir] [rows]
输出 markdown 表格到 stdout。
"""
import csv
import pathlib
import re
import sys

TABLES = ["gantry", "provcapture", "station", "fee_records", "enter", "exit",
          "weight", "cxzt", "trail", "outbox", "archive"]
TITLES = {
    "gantry": "门架抓拍", "provcapture": "省界抓拍", "station": "收费站抓拍",
    "fee_records": "收费流水", "enter": "入口流水", "exit": "出口流水",
    "weight": "省界称重", "cxzt": "服务区流水", "trail": "轨迹聚合",
    "outbox": "ES Outbox", "archive": "原始归档",
}


def rows_of(p):
    if not p.exists():
        return []
    with open(p, newline="") as f:
        return list(csv.DictReader(f))


def bench(d, t, m, n):
    p = d / f"bench-{n}-{t}-{m}.csv"
    if not p.exists():
        return None
    with open(p, newline="") as f:
        rows = list(csv.reader(f))
    if not rows:
        return None
    vals = rows[-1]
    if vals[0] in ("rows", "table"):
        vals = rows[1] if len(rows) > 1 else []
    if not vals:
        return None
    keys = ["rows", "table", "mode", "rep", "sec", "rps", "heap", "idx",
            "total", "bpr", "wal"]
    r = dict(zip(keys, vals))
    return {k: (float(v) if k not in ("table", "mode") else v) for k, v in r.items()}


def idxs(d, kind, t, m, n):
    out = {}
    for r in rows_of(d / f"{kind}-{n}-{t}-{m}.csv"):
        out[r["index_name"]] = int(r["bytes"])
    return out


def qmap(d, t, m, n):
    out = {}
    for r in rows_of(d / f"queries-{n}-{t}-{m}.csv"):
        out.setdefault(r["query"], {})[r["pass"]] = float(r["seconds"])
    return out


def log_sec(d, t, m, n, pattern):
    p = d / f"bench-{n}-{t}-{m}.log"
    if not p.exists():
        return None
    mm = re.search(pattern, p.read_text())
    return float(mm.group(1)) if mm else None


def fmt(x, nd=1):
    return ("%." + str(nd) + "f") % x if x is not None else "-"


def main():
    out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1
                       else "docs/flink/evidence/20261217-flow-opt2")
    base = pathlib.Path(sys.argv[2] if len(sys.argv) > 2
                        else "docs/flink/evidence/20261216-flow-opt")
    n = int(sys.argv[3]) if len(sys.argv) > 3 else 25000000

    print("## 1a. 存储体积：opt（第十三轮）vs opt2（本轮，每表 2,500 万行）\n")
    print("| 表 | heap MiB（opt → opt2） | heap | idx MiB（opt → opt2） | idx | total MiB（opt → opt2） | total | B/行（opt → opt2） | WAL MiB（opt → opt2） | WAL |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    sum_b, sum_o2 = {}, {}
    for t in TABLES:
        ob = bench(base, t, "opt", n)
        o2 = bench(out, t, "opt2", n)
        def pct(a, b):
            if a is None or b is None or a == 0:
                return "-"
            return "%+.1f%%" % ((b - a) * 100.0 / a)
        def pair(a, b, div=1.0, nd=1):
            if a is None and b is None:
                return "-"
            x = fmt(a / div, nd) if a is not None else "-"
            y = fmt(b / div, nd) if b is not None else "-"
            return "%s → %s" % (x, y)
        if ob and o2:
            for k in ("heap", "idx", "total", "bpr", "wal"):
                sum_b[k] = sum_b.get(k, 0) + ob[k]
                sum_o2[k] = sum_o2.get(k, 0) + o2[k]
        print("| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            TITLES[t],
            pair(ob["heap"] if ob else None, o2["heap"] if o2 else None, 1048576),
            pct(ob["heap"] if ob else None, o2["heap"] if o2 else None),
            pair(ob["idx"] if ob else None, o2["idx"] if o2 else None, 1048576),
            pct(ob["idx"] if ob else None, o2["idx"] if o2 else None),
            pair(ob["total"] if ob else None, o2["total"] if o2 else None, 1048576),
            pct(ob["total"] if ob else None, o2["total"] if o2 else None),
            pair(ob["bpr"] if ob else None, o2["bpr"] if o2 else None),
            pair(ob["wal"] if ob else None, o2["wal"] if o2 else None, 1048576),
            pct(ob["wal"] if ob else None, o2["wal"] if o2 else None)))
    if sum_b:
        print("| **合计** | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            pair(sum_b["heap"], sum_o2["heap"], 1048576),
            pct(sum_b["heap"], sum_o2["heap"]),
            pair(sum_b["idx"], sum_o2["idx"], 1048576),
            pct(sum_b["idx"], sum_o2["idx"]),
            pair(sum_b["total"], sum_o2["total"], 1048576),
            pct(sum_b["total"], sum_o2["total"]),
            pair(sum_b["total"] / (n * max(1, len([1 for t in TABLES if bench(base, t, "opt", n) and bench(out, t, "opt2", n)]))),
                 sum_o2["total"] / (n * max(1, len([1 for t in TABLES if bench(base, t, "opt", n) and bench(out, t, "opt2", n)])))),
            pair(sum_b["wal"], sum_o2["wal"], 1048576),
            pct(sum_b["wal"], sum_o2["wal"])))

    print("\n## 1b. 带索引 COPY 耗时：opt（第十三轮）vs opt2（本轮）\n")
    print("| 表 | opt COPY s | opt 行/s | opt2 COPY s | opt2 行/s | opt2 等盘速折算 s | opt2/opt 原始秒 |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for t in TABLES:
        ob = bench(base, t, "opt", n)
        o2 = bench(out, t, "opt2", n)
        if not o2:
            continue
        norm = None
        ratio = "-"
        if ob:
            rate = (ob["heap"] + ob["idx"] + ob["wal"]) / ob["sec"]
            norm = (o2["heap"] + o2["idx"] + o2["wal"]) / rate
            ratio = "%.2fx" % (o2["sec"] / ob["sec"])
        print("| %s | %s | %s | %s | %s | %s | %s |" % (
            TITLES[t], fmt(ob["sec"] if ob else None), fmt(ob["rps"] if ob else None, 0),
            fmt(o2["sec"]), fmt(o2["rps"], 0), fmt(norm), ratio))

    print("\n## 2. 逐索引体积（构建态 index-* vs 写入后 benchidx-*，MiB）\n")
    print("| 表 | 索引 | opt 构建态 | opt2 构建态 | 构建态变化 | opt2 写入后 | opt2 写入/构建 |")
    print("|---|---|---:|---:|---:|---:|---:|")
    def canon(name):
        return name.replace("opt2_", "").replace("opt_", "")

    for t in TABLES:
        oi = {canon(k): v for k, v in idxs(base, "index", t, "opt", n).items()}
        o2i = {canon(k): v for k, v in idxs(out, "index", t, "opt2", n).items()}
        o2b = {canon(k): v for k, v in idxs(out, "benchidx", t, "opt2", n).items()}
        if not o2i and not o2b:
            continue
        for name in sorted(set(oi) | set(o2i) | set(o2b),
                           key=lambda k: -(o2b.get(k, o2i.get(k, oi.get(k, 0))))):
            a, b, c = oi.get(name), o2i.get(name), o2b.get(name)
            chg = "%+.1f%%" % ((b - a) * 100.0 / a) if (a and b) else "-"
            bloat = "%+.1f%%" % ((c - b) * 100.0 / b) if (b and c) else "-"
            print("| %s | %s | %s | %s | %s | %s | %s |" % (
                TITLES[t], name, fmt(a / 1048576 if a else None), fmt(b / 1048576 if b else None),
                chg, fmt(c / 1048576 if c else None), bloat))

    print("\n## 3. 查询（冷/热，秒）：opt（第十三轮）vs opt2（本轮）\n")
    print("| 表 | 查询 | opt 冷 | opt 热 | opt2 冷 | opt2 热 | 冷态变化 | 热态变化 |")
    print("|---|---|---:|---:|---:|---:|---:|---:|")
    for t in TABLES:
        qo, q2 = qmap(base, t, "opt", n), qmap(out, t, "opt2", n)
        for label in sorted(set(qo) | set(q2)):
            def v(q, m, p):
                return q.get(m, {}).get(p)
            a1, a2 = v(qo, label, "1"), v(qo, label, "2")
            b1, b2 = v(q2, label, "1"), v(q2, label, "2")
            c1 = "%+.2fx" % ((b1 - a1) / a1) if (a1 and b1 and a1 > 0) else "-"
            c2 = "%+.2fx" % ((b2 - a2) / a2) if (a2 and b2 and a2 > 0) else "-"
            print("| %s | %s | %s | %s | %s | %s | %s | %s |" % (
                TITLES[t], label, fmt(a1, 4), fmt(a2, 4), fmt(b1, 4), fmt(b2, 4), c1, c2))

    print("\n## 4. 同场三模式校准（enter，2,500 万行）\n")
    print("| 指标 | legacy | opt | opt2 |")
    print("|---|---:|---:|---:|")
    bl = bench(out, "enter", "legacy", n)
    bo = bench(out, "enter", "opt", n)
    b2 = bench(out, "enter", "opt2", n)
    if bl and bo and b2:
        for label, k, div in (("COPY s", "sec", 1), ("行/s", "rps", 1),
                              ("heap MiB", "heap", 1048576), ("idx MiB", "idx", 1048576),
                              ("total MiB", "total", 1048576), ("B/行", "bpr", 1),
                              ("WAL MiB", "wal", 1048576)):
            print("| %s | %.1f | %.1f | %.1f |" % (label, bl[k] / div, bo[k] / div, b2[k] / div))
    print("\n## 5. 索引构建/重建耗时（秒，两轮盘速不同，只看量级）\n")
    print("| 表 | opt 构建 s（13 轮） | opt2 满表 REINDEX s（本轮） |")
    print("|---|---:|---:|")
    for t in TABLES:
        ob = log_sec(base, t, "opt", n, r"索引构建 ([0-9.]+)s")
        o2c = log_sec(out, t, "opt2", n, r"重建索引 ([0-9.]+)s")
        print("| %s | %s | %s |" % (TITLES[t], fmt(ob), fmt(o2c)))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""汇总 openGauss 基准证据目录的 CSV，输出 markdown 表（供 34 号文档引用）。"""
from __future__ import annotations

import csv
import glob
import os
import sys


def read_csv(path: str) -> list[dict]:
    with open(path, newline="") as f:
        return list(csv.DictReader(f))


def main() -> int:
    out_dir = sys.argv[1] if len(sys.argv) > 1 else "docs/flink/evidence/20261216-og-bench"

    print("## bench（带索引 COPY）\n")
    print("| rows | case | variant | index | 秒 | 行/s | heap MiB | idx MiB | total MiB | B/行 | WAL MiB |")
    print("|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|")
    for p in sorted(glob.glob(os.path.join(out_dir, "bench-*.csv"))):
        for r in read_csv(p):
            print(
                f"| {r['rows']} | {r['case']} | {r['variant']} | {r['index_mode']} | "
                f"{float(r['seconds']):.2f} | {int(r['rows_per_sec']):,} | "
                f"{int(r['heap_bytes'])/1048576:.1f} | {int(r['idx_bytes'])/1048576:.1f} | "
                f"{int(r['total_bytes'])/1048576:.1f} | {r['bpr']} | "
                f"{int(r['wal_bytes'])/1048576:.1f} |"
            )

    print("\n## index（构建）\n")
    print("| case | variant | mode | 个数 | 构建秒 | 索引 MiB |")
    print("|---|---|---|---:|---:|---:|")
    for p in sorted(glob.glob(os.path.join(out_dir, "index-*.csv"))):
        for r in read_csv(p):
            print(
                f"| {r['case']} | {r['variant']} | {r['index_mode']} | {r['index_count']} | "
                f"{float(r['index_seconds']):.2f} | {int(r['index_bytes'])/1048576:.1f} |"
            )

    print("\n## queries\n")
    print("| case | variant | mode | query | pass | 秒 |")
    print("|---|---|---|---|---:|---:|")
    for p in sorted(glob.glob(os.path.join(out_dir, "queries-*.csv"))):
        for r in read_csv(p):
            print(
                f"| {r['case']} | {r['variant']} | {r['index_mode']} | {r['query']} | "
                f"{r['pass']} | {float(r['seconds']):.4f} |"
            )

    print("\n## 逐索引体积（写入后）\n")
    print("| 文件 | index | bytes MiB | unique |")
    print("|---|---|---:|---|")
    for p in sorted(glob.glob(os.path.join(out_dir, "benchidx-*.csv"))):
        base = os.path.basename(p)
        for r in read_csv(p):
            print(
                f"| {base} | {r['index_name']} | {int(r['bytes'])/1048576:.1f} | {r['unique']} |"
            )
    return 0


if __name__ == "__main__":
    sys.exit(main())

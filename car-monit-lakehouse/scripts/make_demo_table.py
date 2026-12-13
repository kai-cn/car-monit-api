#!/usr/bin/env python3
"""从真实 Bronze 表切一个可承载的子集表，供 Silver/Gold 单机跑通。

为什么需要它
------------
`SilverPipeline._load_day` 是 ``scan.to_arrow().to_pylist()``——整日全量进 Python 对象。
2000 万行 × 26 列在 8GB 机器上必然 OOM。这不是"偷懒"，是 Python 基座的已知边界
（README 写明"中小规模"）。要在真实行上验证 Silver/Gold 的**语义**，就得把数据缩到
单机能承载的量级，同时保持：同 schema（字段 ID 一致）、同加密、同来源分布。

做法：按 kafka_partition 取模抽样，写成 ``bronze.bronze_demo``，字段 ID 原样复制，
下游 Silver 只要把 ``LAKEHOUSE_TABLE`` 指向它即可，不用改一行代码。

用法：
    PYTHONPATH=src python3 scripts/make_demo_table.py --rows 300000
"""
from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

import pyarrow as pa

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from lakehouse.catalog import build_catalog  # noqa: E402
from lakehouse.config import Config  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--rows", type=int, default=300_000)
    ap.add_argument("--source", default="bronze.bronze_raw_event")
    ap.add_argument("--target", default="bronze.bronze_demo")
    ap.add_argument("--force", action="store_true", help="已存在则先删")
    args = ap.parse_args()

    cfg = Config.load()
    catalog = build_catalog(cfg)
    src = catalog.load_table(args.source)

    namespace, name = args.target.split(".")
    if catalog.table_exists(args.target):
        if not args.force:
            print(f"{args.target} 已存在，加 --force 覆盖")
            return 1
        catalog.drop_table(args.target)

    # 取一整批（按文件顺序），再截断到目标行数：比随机采样快，且分布与写入顺序一致
    arrow = src.scan().to_arrow()
    total = arrow.num_rows
    if total <= args.rows:
        subset = arrow
    else:
        step = max(1, total // args.rows)
        idx = pa.array(range(0, total, step)[: args.rows])
        subset = arrow.take(idx)

    target = catalog.create_table(
        args.target,
        schema=src.schema(),
        partition_spec=src.spec(),
        properties={"write.parquet.compression-codec": "zstd"},
    )
    target.append(subset)
    print(f"{args.target}: {subset.num_rows} 行（源 {total} 行，抽样步长 "
          f"{max(1, total // max(1, args.rows))}），字段 {len(src.schema().fields)} 个")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

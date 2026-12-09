#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
从 PostgreSQL 版建表脚本生成 openGauss 7.0 列存建表脚本。

背景：
  - 原脚本面向 PostgreSQL + citus columnar（`USING columnar` / `relam='columnar'`）；
  - openGauss 7.0 原生列存是建表选项 `WITH (ORIENTATION=COLUMN, COMPRESSION=...)`，
    没有 citus 扩展，也不支持 `CREATE TABLE ... PARTITION OF`；
  - openGauss 列存**支持** UPDATE/DELETE（citus 列存不支持），因此不需要冷热分层；
  - openGauss 列存**不支持**唯一索引与 `INSERT ... ON CONFLICT`（psort 访问方法限制）。

用法：
  python3 gen-og-schema.py --src deploy/sql --out deploy/sql/og
"""

import argparse
import os
import re

# 需要转成列存的大表（纯追加、按时间范围扫描）
COLUMNAR_TABLES = [
    "ods_rt_szdn_snapshot_flow_addcode",
    "ods_rt_szdn_snapshot_flow_provcapture_addcode",
    "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
    "ods_lwzxsfsj_fee_records_01",
    "ods_lwzxsfsj_fee_station_enter_01",
    "ods_lwzxsfsj_fee_station_exit_01",
    "ods_szdn_province_border_vehicle_weight_newstructure",
    "ods_cxzt_fwqclls",
]

TRAIL_TABLE = "zdata_trail_fitting"


def split_blocks(sql):
    """把 SQL 文本切成 (table_name, block_text) 列表，只保留 CREATE TABLE 块。"""
    blocks = []
    pattern = re.compile(
        r'CREATE TABLE IF NOT EXISTS "([A-Za-z0-9_]+)"\s*\(', re.M)
    for m in pattern.finditer(sql):
        name = m.group(1)
        start = m.start()
        # 从 '(' 开始做括号配平，找到语句结束的 ';'
        i = sql.index("(", m.end() - 1)
        depth = 0
        j = i
        while j < len(sql):
            ch = sql[j]
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        semi = sql.index(";", j)
        blocks.append((name, sql[start:semi + 1]))
    return blocks


def to_columnar(block, compression="HIGH"):
    """在 CREATE TABLE 语句末尾插入 openGauss 列存选项。"""
    body = block.rstrip().rstrip(";")
    return "%s\nWITH (ORIENTATION=COLUMN, COMPRESSION=%s);" % (body, compression)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default="deploy/sql")
    ap.add_argument("--out", default="deploy/sql/og")
    ap.add_argument("--compression", default="HIGH",
                    choices=["NONE", "LOW", "MEDIUM", "HIGH"])
    args = ap.parse_args()

    src = os.path.join(args.src, "01-base-tables.sql")
    sql = open(src, encoding="utf-8").read()
    blocks = dict(split_blocks(sql))

    out_dir = args.out
    os.makedirs(out_dir, exist_ok=True)

    lines = []
    lines.append("-- " + "=" * 74)
    lines.append("-- openGauss 7.0 列存建表脚本（由 gen-og-schema.py 生成，勿手改）")
    lines.append("-- 生成命令: python3 scripts/opengauss/gen-og-schema.py --compression=%s"
                 % args.compression)
    lines.append("-- 说明:")
    lines.append("--   1) 8 张纯追加流水表使用 ORIENTATION=COLUMN + COMPRESSION=%s；"
                 % args.compression)
    lines.append("--   2) openGauss 列存支持 UPDATE/DELETE，故不需要 citus 时代的冷热分层；")
    lines.append("--   3) 列存不支持唯一索引 / ON CONFLICT（psort 限制），幂等由 Sink 层保证。")
    lines.append("-- " + "=" * 74)
    lines.append("")
    lines.append("SET search_path TO jl_data01;")
    lines.append("")

    missing = []
    for t in COLUMNAR_TABLES:
        if t not in blocks:
            missing.append(t)
            continue
        lines.append("-- ---- %s ----" % t)
        lines.append("DROP TABLE IF EXISTS jl_data01.\"%s\" CASCADE;" % t)
        lines.append(to_columnar(blocks[t], args.compression))
        lines.append("")

    # 轨迹表：去掉 PARTITION BY RANGE，改成普通列存表（openGauss 不支持 PARTITION OF）
    trail_block = None
    for name, blk in split_blocks(sql):
        if name == TRAIL_TABLE:
            trail_block = blk
    # 轨迹表在 02-trail-tables.sql 里，这里只做提示
    lines.append("-- 注意：%s 见 02-trail-tables-og.sql（分区语法不同，单独生成）" % TRAIL_TABLE)

    dst = os.path.join(out_dir, "10-columnar-tables.sql")
    open(dst, "w", encoding="utf-8").write("\n".join(lines) + "\n")
    print("生成 %s（列存表 %d 张，压缩=%s）"
          % (dst, len(COLUMNAR_TABLES) - len(missing), args.compression))
    if missing:
        print("警告：源脚本中未找到 %s" % ", ".join(missing))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""
直写 Parquet 上限实测（22 号文档 §9 第 9 项遗留，24 号文档 §8）

问题：既然 PG17/18 的列存写入只有 33 万行/s，能不能绕开 PG，让 Flink 直接写 Parquet？

本脚本只测「上限」——本机、单进程、无网络、无 JDBC：
  1) 按 ods_rt_szdn_snapshot_flow_addcode 的 43 列真实类型造 300 万行；
  2) DuckDB COPY 成 Parquet(zstd)，量吞吐与体积；
  3) 读回来做一次分组聚合，量扫描速度。
与「COPY BINARY 进 PG 列存 334,143 行/s、38.5 B/行」对照，回答「值不值得换存储」。

用法：python3 parquet-direct-bench.py [行数]
"""
import os
import subprocess
import sys
import time

import duckdb

ROWS = int(sys.argv[1]) if len(sys.argv) > 1 else 3_000_000
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "direct-parquet.zstd.parquet")
PG = dict(host="127.0.0.1", port="55418", user="gaussdb", db="routechk2")

# 43 列的真实类型直接从库里取，避免"自己编一个更窄的表"导致对比失真
SQL_TYPES = """
select column_name, data_type, coalesce(character_maximum_length, 0)
from information_schema.columns
where table_schema='jl_data01' and table_name='ods_rt_szdn_snapshot_flow_addcode'
order by ordinal_position
"""


def load_columns():
    env = dict(os.environ, PGPASSWORD="gaussdb")
    out = subprocess.check_output(
        ["psql", "-h", PG["host"], "-p", PG["port"], "-U", PG["user"], "-d", PG["db"],
         "-tAF", "|", "-c", SQL_TYPES], env=env, text=True)
    cols = []
    for line in out.strip().splitlines():
        name, dtype, maxlen = line.split("|")
        cols.append((name, dtype, int(maxlen or 0)))
    return cols


def expr(name, dtype, maxlen, i):
    """按列名给一个接近真实的基数，避免"整列同值"把压缩率算虚。"""
    low_card = ("datasource", "cameratype", "gantryname", "roadcode", "roadname",
                "sectioncode", "sectionname", "tollcode", "tollname", "orgcode",
                "orgname", "direction", "boundarygantrytype", "gantrytype")
    high_card = ("big_id", "deviceid", "hexcode", "pileno", "deviceip", "datauuid",
                 "platenumber", "plate", "passid", "tradeid", "obuid", "obusn")
    if name == "gantrycode":
        return "('G0045' || lpad((g % 402)::varchar, 11, '0'))"
    if name in low_card:
        if dtype in ("smallint", "integer", "bigint"):
            return "(g % 2)"
        return f"('C' || (g % 8)::varchar || repeat('X', {min(maxlen or 12, 12) - 2}))"
    if name in high_card:
        return f"lpad((g % 100000000)::varchar, 18, '0')"
    if dtype in ("character varying", "character", "text"):
        width = min(maxlen or 16, 32)
        return f"left(lpad((g % 1000000)::varchar, {width}, '0'), {width})"
    if dtype in ("smallint", "integer", "bigint"):
        return f"(g % {100 if dtype != 'smallint' else 2})"
    if dtype in ("numeric", "double precision", "real"):
        return "round((g % 100000) / 100.0, 2)"
    if dtype.startswith("timestamp"):
        return "timestamp '2026-09-01 00:00:00' + (g % 2592000) * interval 1 second"
    if dtype == "date":
        return "date '2026-09-01' + (g % 90)"
    if dtype == "boolean":
        return "(g % 2 = 0)"
    return f"'v' || (g % 1000)::varchar"


def main():
    cols = load_columns()
    print(f"列数: {len(cols)}  行数: {ROWS:,}")

    con = duckdb.connect()
    con.execute("set threads=4")
    con.execute("set memory_limit='2GB'")
    con.execute("set preserve_insertion_order=false")

    select = ",\n  ".join(f"{expr(n, t, l, i)} as {n}" for i, (n, t, l) in enumerate(cols))
    src = f"select {select} from range({ROWS}) t(g)"

    if os.path.exists(OUT):
        os.remove(OUT)

    t0 = time.time()
    con.execute(f"copy ({src}) to '{OUT}' (format parquet, compression zstd, row_group_size 150000)")
    wall = time.time() - t0
    size = os.path.getsize(OUT)
    print(f"写 Parquet(zstd): {wall:.2f}s  {ROWS/wall:,.0f} 行/s  "
          f"{size/1024/1024:.1f} MB  {size/ROWS:.1f} B/行")

    t0 = time.time()
    n = con.execute(f"select count(*), count(distinct gantrycode), count(distinct big_id) from read_parquet('{OUT}')").fetchone()
    scan = time.time() - t0
    print(f"读回聚合: {scan:.2f}s  {ROWS/scan:,.0f} 行/s  结果={n}")

    # 只取两列做窄扫描（列存的主场景）
    t0 = time.time()
    agg = con.execute(
        f"select gantrycode, count(*) c from read_parquet('{OUT}') group by 1 order by c desc limit 1"
    ).fetchone()
    scan2 = time.time() - t0
    print(f"单列分组: {scan2:.2f}s  {ROWS/scan2:,.0f} 行/s  最大组={agg}")

    print("\n对照（24 号文档 §2）：COPY BINARY 进 PG18 列存 335,778 行/s、38.5 B/行")


if __name__ == "__main__":
    main()

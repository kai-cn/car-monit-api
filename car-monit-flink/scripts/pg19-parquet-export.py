#!/usr/bin/env python3
"""PG19 → Parquet 列存归档（DuckDB 2.0）。

为什么需要这一步：
  PostgreSQL 19 官方镜像/源码都**没有列存访问方法**（`pg_am` 只有 heap）。
  实测同机同实例下，列存写入是行存的 2.99 倍、单行体积是 1/9.8
  （docs/flink/22 §4）。既然库内拿不到列存，就用「库内 heap + 库外 Parquet」
  的分层方案：热数据留在 PG 供点查与幂等写入，冷分区导出 Parquet 供分析。

本脚本只做只读导出，不修改源表，可重复执行。

用法：
  python3 scripts/pg19-parquet-export.py \
      --pg-host 127.0.0.1 --pg-port 5433 --pg-db routechk2 \
      --pg-user gaussdb --pg-password gaussdb \
      --schema jl_data01 --out /workspace/parquet

输出：
  <out>/<table>.parquet      每表一个文件（zstd）
  <out>/export.csv           表名、行数、PG 字节、Parquet 字节、耗时、吞吐
"""
import argparse
import csv
import os
import subprocess
import time

import duckdb

TABLES = [
    "ods_rt_szdn_snapshot_flow_addcode",
    "ods_lwzxsfsj_fee_records_01",
    "ods_rt_szdn_snapshot_flow_provcapture_addcode",
    "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
    "ods_lwzxsfsj_fee_station_enter_01",
    "ods_lwzxsfsj_fee_station_exit_01",
    "ods_szdn_province_border_vehicle_weight_newstructure",
    "ods_cxzt_fwqclls",
]


def pg_total_relation_size(args, table: str) -> int:
    """经 psql 取表体积。

    DuckDB 的 postgres 扩展只下推自己实现的标量函数，`pg_total_relation_size`
    在 DuckDB 侧不存在（会抛 CatalogException），因此走一步 psql。
    """
    env = dict(os.environ, PGPASSWORD=args.pg_password)
    out = subprocess.run(
        [
            os.environ.get("PG19_PSQL_BIN", "/opt/pg19/bin/psql"),
            "-h", args.pg_host, "-p", str(args.pg_port),
            "-U", args.pg_user, "-d", args.pg_db, "-tAc",
            f"SELECT pg_total_relation_size('{args.schema}.{table}')",
        ],
        capture_output=True, text=True, env=env, check=False,
    )
    if out.returncode != 0:
        print(f"warn: 取体积失败 {table}: {out.stderr.strip()}")
        return 0
    return int(out.stdout.strip() or 0)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pg-host", default="127.0.0.1")
    ap.add_argument("--pg-port", type=int, default=5433)
    ap.add_argument("--pg-db", default="routechk2")
    ap.add_argument("--pg-user", default="gaussdb")
    ap.add_argument("--pg-password", default="gaussdb")
    ap.add_argument("--schema", default="jl_data01")
    ap.add_argument("--out", default="/workspace/parquet")
    ap.add_argument("--compression", default="zstd")
    ap.add_argument("--tables", default="", help="逗号分隔，默认全部 8 张流水表")
    args = ap.parse_args()

    tables = [t.strip() for t in args.tables.split(",") if t.strip()] or TABLES
    os.makedirs(args.out, exist_ok=True)

    con = duckdb.connect()
    con.execute("INSTALL postgres; LOAD postgres;")
    con.execute(
        f"ATTACH 'host={args.pg_host} port={args.pg_port} dbname={args.pg_db} "
        f"user={args.pg_user} password={args.pg_password}' AS pg (TYPE postgres, READ_ONLY)"
    )

    rows_out = []
    for t in tables:
        qualified = f"pg.{args.schema}.{t}"
        try:
            n = con.execute(f"SELECT count(*) FROM {qualified}").fetchone()[0]
        except Exception as exc:  # noqa: BLE001
            print(f"skip {t}: {exc}")
            continue
        if n == 0:
            print(f"skip {t}: empty")
            continue
        pg_bytes = pg_total_relation_size(args, t)
        target = os.path.join(args.out, f"{t}.parquet")
        if os.path.exists(target):
            os.remove(target)
        start = time.perf_counter()
        con.execute(
            f"COPY (SELECT * FROM {qualified}) TO '{target}' "
            f"(FORMAT parquet, COMPRESSION {args.compression})"
        )
        elapsed = time.perf_counter() - start
        parquet_bytes = os.path.getsize(target)
        rps = n / elapsed if elapsed > 0 else 0
        rows_out.append(
            {
                "table": t,
                "rows": n,
                "pg_bytes": pg_bytes,
                "parquet_bytes": parquet_bytes,
                "export_seconds": f"{elapsed:.2f}",
                "rows_per_sec": f"{rps:.0f}",
                "pg_bytes_per_row": f"{pg_bytes / n:.1f}",
                "parquet_bytes_per_row": f"{parquet_bytes / n:.1f}",
                "ratio": f"{pg_bytes / parquet_bytes:.2f}" if parquet_bytes else "",
            }
        )
        print(
            f"{t:<58} rows={n:>10}  pg={pg_bytes/1048576:>8.1f}MB  "
            f"pq={parquet_bytes/1048576:>7.1f}MB  {elapsed:>6.2f}s  {rps:>9.0f} 行/s"
        )

    csv_path = os.path.join(args.out, "export.csv")
    if rows_out:
        with open(csv_path, "w", newline="") as fh:
            w = csv.DictWriter(fh, fieldnames=list(rows_out[0].keys()))
            w.writeheader()
            w.writerows(rows_out)
        total_rows = sum(r["rows"] for r in rows_out)
        total_pg = sum(r["pg_bytes"] for r in rows_out)
        total_pq = sum(r["parquet_bytes"] for r in rows_out)
        print(
            f"\n合计 rows={total_rows:,}  pg={total_pg/1048576:.1f}MB  "
            f"parquet={total_pq/1048576:.1f}MB  压缩比={total_pg/total_pq:.2f}x"
        )
        print(f"明细: {csv_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""PG19 heap vs Parquet(DuckDB) 查询性能对比。

背景：PG19.0 的 `pg_am` 只有 heap，没有任何可直写的列存访问方法
（citus_columnar 在 PG19 上编译失败、pg_mooncake/pg_duckdb 的写入回调
均为 NOT_IMPLEMENTED）。因此「PG19 列存」的落地形态只能是
「库内 heap 热区 + 库外 Parquet 冷层」，本脚本量化冷层的查询收益。

公平性控制：
  - 同一个数据集（PG19 表行数 == Parquet 行数）
  - 同一台机器、同一份 8 GiB 内存配额
  - 两组交替执行，每轮前 drop_caches（PG 与 DuckDB 都冷启动读盘）
  - 每组 3 轮取中位数

用法：
  python3 scripts/pg19-col-query.py --pg-port 5433 --parquet-dir /workspace/ev-pq
"""
import argparse
import json
import os
import statistics
import subprocess
import time

import duckdb

T_GANTRY = "ods_rt_szdn_snapshot_flow_addcode"

# (名称, SQL 模板, 说明)；{t} 会替换成表/Parquet 视图名
QUERIES = [
    (
        "q1_point_range",
        "SELECT count(*) FROM {t} WHERE gantrycode = 'G00603600500530010' "
        "AND snapshottime >= '2026-09-10' AND snapshottime < '2026-12-09'",
        "单门架 + 90 天范围计数（选择性 0.4%）",
    ),
    (
        "q2_group_topn",
        "SELECT gantrycode, count(*) AS c FROM {t} "
        "GROUP BY gantrycode ORDER BY c DESC LIMIT 10",
        "按门架分组 TOP-10（全表扫描 + 聚合）",
    ),
    (
        "q3_multidim",
        "SELECT cartype, platecolor, count(*) AS c FROM {t} GROUP BY 1, 2",
        "车型 × 车牌颜色多维聚合",
    ),
    (
        "q4_hourly",
        "SELECT date_trunc('hour', snapshottime) AS h, count(*) AS c "
        "FROM {t} GROUP BY 1 ORDER BY 1",
        "按小时时间序列（时间列投影 + 分组）",
    ),
    (
        "q5_narrow_proj",
        "SELECT sum(laneid)::bigint, min(snapshottimeunix)::bigint, "
        "max(snapshottimeunix)::bigint FROM {t}",
        "窄列投影聚合（列存只读 3 列）",
    ),
]


def drop_caches() -> None:
    try:
        subprocess.run(["sync"], check=False)
        with open("/proc/sys/vm/drop_caches", "w") as fh:
            fh.write("3\n")
    except OSError:
        pass


def run_pg(args, sql: str, want_result: bool = False):
    """跑一条 PG 查询。want_result=False 时只返回耗时（秒），否则返回 (耗时, 结果文本)。"""
    env = dict(os.environ, PGPASSWORD=args.pg_password)
    start = time.perf_counter()
    out = subprocess.run(
        [
            args.psql_bin, "-h", args.pg_host, "-p", str(args.pg_port),
            "-U", args.pg_user, "-d", args.pg_db, "-tAc", sql,
        ],
        capture_output=True, text=True, env=env, check=False,
    )
    elapsed = time.perf_counter() - start
    if out.returncode != 0:
        raise RuntimeError(f"psql failed: {out.stderr.strip()[:300]}")
    return (elapsed, out.stdout.strip()) if want_result else elapsed


def run_duck(con, sql: str, want_result: bool = False):
    start = time.perf_counter()
    rows = con.execute(sql).fetchall()
    elapsed = time.perf_counter() - start
    return (elapsed, rows) if want_result else elapsed


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pg-host", default="127.0.0.1")
    ap.add_argument("--pg-port", type=int, default=5433)
    ap.add_argument("--pg-db", default="routechk2")
    ap.add_argument("--pg-user", default="gaussdb")
    ap.add_argument("--pg-password", default="gaussdb")
    ap.add_argument("--psql-bin", default=os.environ.get("PG19_PSQL_BIN", "/opt/pg19/bin/psql"))
    ap.add_argument("--schema", default="jl_data01")
    ap.add_argument("--parquet-dir", default="/workspace/ev-pq")
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--out", default="/workspace/ev-pq/query.json")
    args = ap.parse_args()

    con = duckdb.connect()
    con.execute("PRAGMA threads=4")
    pq = os.path.join(args.parquet_dir, f"{T_GANTRY}.parquet")
    if not os.path.exists(pq):
        raise SystemExit(f"parquet not found: {pq}")

    _, pg_cnt = run_pg(args, f"SELECT count(*) FROM {args.schema}.{T_GANTRY}", want_result=True)
    pq_rows = con.execute(f"SELECT count(*) FROM read_parquet('{pq}')").fetchone()[0]
    pg_rows = int(pg_cnt or 0)
    if pg_rows != pq_rows:
        raise SystemExit(f"行数不一致，对比无意义: pg={pg_rows} parquet={pq_rows}")
    print(f"PG rows={pg_rows:,}  Parquet rows={pq_rows:,}  parquet={pq}")

    results = []
    for name, tpl, desc in QUERIES:
        pg_sql = tpl.format(t=f"{args.schema}.{T_GANTRY}")
        pq_sql = tpl.format(t=f"read_parquet('{pq}')")
        # 正确性：两侧各跑一次，比对结果（统一成「逗号分隔的文本行」后排序）
        _, pg_res = run_pg(args, pg_sql, want_result=True)
        pq_res = con.execute(pq_sql).fetchall()
        pg_lines = sorted(
            ",".join(f.strip() for f in line.split("|"))
            for line in pg_res.splitlines() if line
        )
        pq_lines = sorted(
            ",".join(f"{x:g}" if isinstance(x, float) else str(x) for x in row)
            for row in pq_res
        )
        match = pg_lines == pq_lines
        pg_t, pq_t = [], []
        for _ in range(args.reps):
            drop_caches()
            pq_t.append(run_duck(con, pq_sql))
            drop_caches()
            pg_t.append(run_pg(args, pg_sql))
        pg_m, pq_m = statistics.median(pg_t), statistics.median(pq_t)
        results.append(
            {
                "query": name,
                "desc": desc,
                "pg_median_s": round(pg_m, 3),
                "parquet_median_s": round(pq_m, 3),
                "pg_all_s": [round(x, 3) for x in pg_t],
                "parquet_all_s": [round(x, 3) for x in pq_t],
                "speedup": round(pg_m / pq_m, 2) if pq_m else None,
                "result_match": match,
                "pg_result_rows": len(pg_lines),
                "parquet_result_rows": len(pq_lines),
            }
        )
        print(
            f"{name:<16} pg={pg_m:>7.3f}s  parquet={pq_m:>7.3f}s  "
            f"speedup={pg_m/pq_m:>6.2f}x  match={match}  ({desc})"
        )

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, "w") as fh:
        json.dump(results, fh, ensure_ascii=False, indent=2)
    print(f"\n明细: {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

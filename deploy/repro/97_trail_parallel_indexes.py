#!/usr/bin/env python3
"""分区表并行索引构建：逐 leaf 分区并发 CREATE INDEX，再由父表 CREATE INDEX 挂载子索引。

背景：PostgreSQL 对分区父表执行 CREATE INDEX 时是**单后端串行**逐分区构建的；
7 GB 容器下无法靠无限加大 maintenance_work_mem / 并行 worker 提速（GIN 曾两次 OOM）。
改为按 leaf 分区并发建索引：每个分区独立连接、独立 maintenance_work_mem 预算，
CPU 与 I/O 可真正并行，且内存上限可控（concurrency × mem + shared_buffers < 容器限额）。

完成后在父表执行同定义 CREATE INDEX，PG 会自动 ATTACH 已存在的匹配子索引（元数据操作，秒级），
因此对外 SQL 契约与单父表 CREATE INDEX 完全一致。

用法示例：
  python3 deploy/repro/97_trail_parallel_indexes.py \
      --db traffic --index-name ix_opt2_trail_fitting_plate_time \
      --definition '(plate, extime)' --concurrency 3 --mem 512MB --workers 1 \
      --out-dir docs/flink/evidence/20261228-trail-perf-v2/run/indexes
"""
import argparse
import concurrent.futures
import json
import os
import subprocess
import sys
import time

PSQL_ENV = dict(os.environ, PGPASSWORD="pg-test-2026")


def psql(db, sql, extra=None):
    cmd = ["psql", "-h", "127.0.0.1", "-p", "5433", "-U", "postgres", "-d", db,
           "-v", "ON_ERROR_STOP=1", "-X", "-q", "-tAc", sql]
    if extra:
        cmd = cmd[:-1] + ["-c", sql]
    r = subprocess.run(cmd, env=PSQL_ENV, capture_output=True, text=True)
    return r.returncode, r.stdout.strip(), r.stderr.strip()


def leaf_partitions(db, schema, parent, min_size):
    sql = f"""
    SELECT c.relname, pg_relation_size(c.oid) AS bytes
    FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
    WHERE i.inhparent = '{schema}.{parent}'::regclass AND c.relkind = 'r'
      AND pg_relation_size(c.oid) >= {min_size}
    ORDER BY pg_relation_size(c.oid) DESC
    """
    rc, out, err = psql(db, sql)
    if rc != 0:
        raise RuntimeError(err)
    return [tuple(line.split("|")) for line in out.splitlines() if line.strip()]




def parse_definition(definition):
    """支持 '(cols) UNIQUE' 或 'UNIQUE (cols)' 两种写法。"""
    d = definition.strip()
    unique = d.upper().startswith("UNIQUE ") or d.upper().endswith(" UNIQUE")
    if d.upper().startswith("UNIQUE "):
        key_def = d[len("UNIQUE "):]
    elif d.upper().endswith(" UNIQUE"):
        key_def = d[:-len(" UNIQUE")]
    else:
        key_def = d
    return unique, key_def.strip()

def build_one(db, schema, part, index_name, definition, mem, workers, out_dir, tag):
    child_idx = f"{part}_{index_name}"
    unique, key_def = parse_definition(definition)
    create = "CREATE UNIQUE INDEX" if unique else "CREATE INDEX"
    sql = (f"SET maintenance_work_mem = '{mem}'; "
           f"SET max_parallel_maintenance_workers = {workers}; "
           f"\\timing on\n"
           f"{create} IF NOT EXISTS {child_idx} ON {schema}.{part} {key_def};")
    t0 = time.time()
    log_path = os.path.join(out_dir, f"{tag}-{part}.log")
    with open(log_path, "w", encoding="utf-8") as f:
        p = subprocess.run(["psql", "-h", "127.0.0.1", "-p", "5433", "-U", "postgres", "-d", db,
                            "-v", "ON_ERROR_STOP=1", "-X"],
                           env=PSQL_ENV, input=sql, stdout=f, stderr=subprocess.STDOUT, text=True)
    elapsed = time.time() - t0
    return {"partition": part, "index": child_idx, "rc": p.returncode,
            "elapsed_s": round(elapsed, 2), "log": log_path}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default="traffic")
    ap.add_argument("--schema", default="jl_data01")
    ap.add_argument("--parent", default="zdata_trail_fitting")
    ap.add_argument("--index-name", required=True)
    ap.add_argument("--definition", required=True, help="如 '(plate, extime)' 或 'USING gin (plate gin_trgm_ops)'")
    ap.add_argument("--concurrency", type=int, default=3)
    ap.add_argument("--mem", default="512MB")
    ap.add_argument("--workers", type=int, default=1)
    ap.add_argument("--min-size", type=int, default=1024 * 1024)
    ap.add_argument("--skip-attach", action="store_true")
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--tag", default="idx")
    args = ap.parse_args()

    os.makedirs(args.out_dir, exist_ok=True)
    parts = leaf_partitions(args.db, args.schema, args.parent, args.min_size)
    print(f"[{args.tag}] leaf 分区 {len(parts)} 个: " + ", ".join(p[0] for p in parts), flush=True)
    t0 = time.time()
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.concurrency) as ex:
        futs = [ex.submit(build_one, args.db, args.schema, p[0], args.index_name,
                          args.definition, args.mem, args.workers, args.out_dir, args.tag)
                for p in parts]
        for fut in concurrent.futures.as_completed(futs):
            r = fut.result()
            results.append(r)
            print(f"  {r['partition']}: rc={r['rc']} {r['elapsed_s']}s", flush=True)
    results.sort(key=lambda x: x["partition"])
    if any(r["rc"] != 0 for r in results):
        print("ERROR: 有分区建索引失败，见日志", file=sys.stderr)
        return 1
    child_elapsed = time.time() - t0

    attach = None
    if not args.skip_attach:
        # 父表同定义 CREATE INDEX：若所有子索引定义匹配，PG 直接 ATTACH（不重建）
        unique, key_def = parse_definition(args.definition)
        create = "CREATE UNIQUE INDEX" if unique else "CREATE INDEX"
        sql = (f"\\timing on\n"
               f"{create} IF NOT EXISTS {args.index_name} "
               f"ON {args.schema}.{args.parent} {key_def};")
        t1 = time.time()
        log_path = os.path.join(args.out_dir, f"{args.tag}-attach.log")
        with open(log_path, "w", encoding="utf-8") as f:
            p = subprocess.run(["psql", "-h", "127.0.0.1", "-p", "5433", "-U", "postgres", "-d", args.db,
                                "-v", "ON_ERROR_STOP=1", "-X"],
                               env=PSQL_ENV, input=sql, stdout=f, stderr=subprocess.STDOUT, text=True)
        attach = {"rc": p.returncode, "elapsed_s": round(time.time() - t1, 2), "log": log_path}
        print(f"  ATTACH parent: rc={attach['rc']} {attach['elapsed_s']}s", flush=True)
        if p.returncode != 0:
            return 1

    summary = {
        "index_name": args.index_name, "definition": args.definition,
        "concurrency": args.concurrency, "mem": args.mem, "workers": args.workers,
        "partitions": results, "child_build_wall_s": round(child_elapsed, 2),
        "child_build_sum_s": round(sum(r["elapsed_s"] for r in results), 2),
        "attach": attach, "total_wall_s": round(time.time() - t0, 2),
    }
    out = os.path.join(args.out_dir, f"{args.tag}.json")
    with open(out, "w", encoding="utf-8") as f:
        json.dump(summary, f, ensure_ascii=False, indent=2)
    print(f"[{args.tag}] DONE wall={summary['total_wall_s']}s -> {out}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

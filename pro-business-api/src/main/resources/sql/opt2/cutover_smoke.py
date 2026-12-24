#!/usr/bin/env python3
"""切名/回滚演练 + 切名后冒烟（列数/分区/约束/索引 EXPLAIN）。输出 JSON 到 stdout。"""
import json
import os
import subprocess
import sys

import psycopg

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from migrate_opt2 import CONN  # noqa: E402

BASE_TABLES = [
    "ods_rt_szdn_snapshot_flow_addcode",
    "ods_rt_szdn_snapshot_flow_provcapture_addcode",
    "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
    "ods_lwzxsfsj_fee_records_01",
    "ods_lwzxsfsj_fee_station_enter_01",
    "ods_lwzxsfsj_fee_station_exit_01",
    "ods_szdn_province_border_vehicle_weight_newstructure",
    "ods_cxzt_fwqclls",
    "zdata_trail_fitting",
    "search_sync_outbox",
    "ods_raw_event_archive",
    "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext",
    "ods_lwzxsfsj_fee_records_01_ext",
    "ods_lwzxsfsj_fee_station_enter_01_ext",
    "ods_lwzxsfsj_fee_station_exit_01_ext",
]


def run_sql(name):
    env = dict(os.environ)
    env.setdefault("PGPASSWORD", CONN["password"])
    env.setdefault("PGCLIENTENCODING", "UTF8")
    cmd = ["psql", "-h", str(CONN["host"]), "-p", str(CONN["port"]), "-U", CONN["user"],
           "-d", CONN["dbname"], "-v", "ON_ERROR_STOP=1", "-q", "-f", os.path.join(HERE, name)]
    r = subprocess.run(cmd, env=env, capture_output=True, text=True)
    if r.returncode != 0:
        sys.stderr.write(r.stdout + r.stderr)
        raise SystemExit(f"failed {name}")


def snapshot(conn, label):
    with conn.cursor() as cur:
        info = {"label": label, "tables": {}}
        for t in BASE_TABLES:
            cur.execute("""SELECT c.relkind, count(*) FILTER (WHERE a.attnum > 0 AND NOT a.attisdropped)
                           FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                           LEFT JOIN pg_attribute a ON a.attrelid=c.oid
                           WHERE n.nspname='jl_data01' AND c.relname=%s GROUP BY c.relkind""", (t,))
            row = cur.fetchone()
            if not row:
                info["tables"][t] = {"exists": False}
                continue
            kind, ncols = row
            cur.execute(f"SELECT count(*) FROM jl_data01.{t}")
            n = cur.fetchone()[0]
            info["tables"][t] = {"relkind": kind, "columns": ncols, "rows": n}
        cur.execute("""SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                       WHERE n.nspname='jl_data01' AND c.relname LIKE '%_opt2' AND c.relkind IN ('r','p')""")
        info["shadow_tables_left"] = cur.fetchone()[0]
        cur.execute("""SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                       WHERE n.nspname='jl_data01' AND c.relname LIKE '%_legacy' AND c.relkind='r'""")
        info["legacy_tables_left"] = cur.fetchone()[0]
    conn.commit()
    return info


def main():
    out = {"steps": []}
    with psycopg.connect(**CONN) as conn:
        out["steps"].append(snapshot(conn, "pre-cutover (shadow)"))

        run_sql("004_cutover.sql")
        out["steps"].append(snapshot(conn, "after-cutover (opt2 live)"))

        # 切名后 EXPLAIN 冒烟
        explains = {
            "gantry_plate_time": "EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE plate='赣B21E85' ORDER BY snapshottime DESC LIMIT 10",
            "fee_plate_time": "EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM jl_data01.ods_lwzxsfsj_fee_records_01 WHERE plate='赣B21E85' ORDER BY transtime DESC LIMIT 10",
            "outbox_pending": "EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM jl_data01.search_sync_outbox WHERE status=0 ORDER BY id LIMIT 10",
            "trail_plate_time": "EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM jl_data01.zdata_trail_fitting WHERE plate='赣K05828' ORDER BY extime DESC LIMIT 10",
        }
        out["explain"] = {}
        with conn.cursor() as cur:
            for k, sql in explains.items():
                cur.execute(sql)
                out["explain"][k] = [r[0] for r in cur.fetchall()]
            # 切名后约束/索引存在性
            cur.execute("""SELECT conname, contype FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace
                           WHERE n.nspname='jl_data01' AND c.conrelid='jl_data01.zdata_trail_fitting'::regclass ORDER BY 1""")
            out["trail_constraints"] = [list(r) for r in cur.fetchall()]
            cur.execute("""SELECT indexname FROM pg_indexes WHERE schemaname='jl_data01'
                           AND tablename IN ('search_sync_outbox','zdata_trail_fitting','ods_rt_szdn_snapshot_flow_addcode')
                           ORDER BY 1""")
            out["indexes_sample"] = [r[0] for r in cur.fetchall()]
            # 雪花样例解码
            cur.execute("SELECT big_id, opt2_snowflake_decode(big_id)::text FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode ORDER BY big_id LIMIT 2")
            out["snowflake_samples"] = [list(r) for r in cur.fetchall()]
        conn.commit()

        run_sql("005_rollback.sql")
        out["steps"].append(snapshot(conn, "after-rollback (legacy live)"))

        run_sql("004_cutover.sql")
        run_sql("006_column_comments.sql")
        out["steps"].append(snapshot(conn, "final-cutover (opt2 live)"))
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()

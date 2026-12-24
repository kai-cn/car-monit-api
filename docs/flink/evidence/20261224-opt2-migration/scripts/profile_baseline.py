#!/usr/bin/env python3
"""对 traffic.jl_data01 中 10 张目标表做基线画像（非空/基数/样例值），输出 JSON 到 stdout。

用法（WSL）：
  python3 profile_baseline.py > baseline_profile.json
连接参数可用环境变量覆盖：PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDATABASE。
"""
import json
import os

import psycopg

TABLES = [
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
]

CONN = dict(
    host=os.environ.get("PGHOST", "127.0.0.1"),
    port=int(os.environ.get("PGPORT", "5433")),
    user=os.environ.get("PGUSER", "postgres"),
    password=os.environ.get("PGPASSWORD", "pg-test-2026"),
    dbname=os.environ.get("PGDATABASE", "traffic"),
    client_encoding="UTF8",
)


def qi(name: str) -> str:
    return '"' + name.replace('"', '""') + '"'


def main() -> None:
    out = {}
    with psycopg.connect(**CONN) as conn:
        with conn.cursor() as cur:
            for t in TABLES:
                cur.execute(
                    """select column_name, data_type from information_schema.columns
                       where table_schema='jl_data01' and table_name=%s order by ordinal_position""",
                    (t,),
                )
                cols = cur.fetchall()
                cur.execute(f"select count(*) from jl_data01.{qi(t)}")
                total = cur.fetchone()[0]
                tinfo = {"rows": total, "columns": {}}
                for name, dtype in cols:
                    cur.execute(
                        f"""select count(*) filter (where {qi(name)} is not null),
                                   count(distinct {qi(name)})
                            from jl_data01.{qi(t)}"""
                    )
                    nonnull, ndistinct = cur.fetchone()
                    cinfo = {"type": dtype, "non_null": nonnull, "distinct": ndistinct}
                    if dtype in (
                        "character varying",
                        "text",
                        "smallint",
                        "integer",
                        "bigint",
                        "numeric",
                        "double precision",
                        "boolean",
                    ) and ndistinct and ndistinct <= 60:
                        cur.execute(
                            f"""select {qi(name)}::text, count(*) from jl_data01.{qi(t)}
                                group by 1 order by 2 desc, 1 nulls last limit 60"""
                        )
                        cinfo["values"] = [[v, c] for v, c in cur.fetchall()]
                    tinfo["columns"][name] = cinfo
                out[t] = tinfo
    json.dump(out, __import__("sys").stdout, ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""对比 legacy(*_legacy) 与 opt2(当前生效表) 的列集合，输出每表缺失列/新增列。"""
import json
import sys

import psycopg

CONN = dict(host="127.0.0.1", port=5433, user="postgres", password="pg-test-2026",
            dbname="traffic", client_encoding="UTF8", options="-c search_path=jl_data01")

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

with psycopg.connect(**CONN) as conn, conn.cursor() as cur:
    def cols(table):
        cur.execute("""SELECT column_name, data_type, col_description(
                          (quote_ident(table_schema)||'.'||quote_ident(table_name))::regclass, ordinal_position)
                       FROM information_schema.columns
                       WHERE table_schema='jl_data01' AND table_name=%s ORDER BY ordinal_position""", (table,))
        return [(r[0], r[1], r[2]) for r in cur.fetchall()]

    out = {}
    for t in TABLES:
        lc = cols(t + "_legacy")
        oc = cols(t)
        lnames = [c[0] for c in lc]
        onames = [c[0] for c in oc]
        dropped = [c for c in lc if c[0] not in set(onames)]
        added = [c for c in oc if c[0] not in set(lnames)]
        out[t] = {
            "legacy_count": len(lc),
            "opt2_count": len(oc),
            "dropped_count": len(dropped),
            "dropped": [{"column": c[0], "type": c[1], "legacy_comment": c[2]} for c in dropped],
            "added": [{"column": c[0], "type": c[1], "opt2_comment": c[2]} for c in added],
        }
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)

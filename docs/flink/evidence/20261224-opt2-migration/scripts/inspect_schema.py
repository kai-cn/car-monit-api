#!/usr/bin/env python3
import sys
import psycopg

CONN = dict(host="127.0.0.1", port=5433, user="postgres", password="pg-test-2026",
            dbname="traffic", client_encoding="UTF8")
tables = sys.argv[1:] or [
    "ods_szdn_gantry", "ods_szdn_gantry_ip", "ods_szdn_section", "ods_szdn_toll",
    "ods_szdn_toll_station_ip", "ods_szdn_service", "ods_yhgl_v_base_org", "zdata_location_dict",
]
with psycopg.connect(**CONN) as conn, conn.cursor() as cur:
    for t in tables:
        cur.execute("""select column_name, data_type from information_schema.columns
                       where table_schema='jl_data01' and table_name=%s order by ordinal_position""", (t,))
        cols = cur.fetchall()
        cur.execute(f'select count(*) from jl_data01."{t}"')
        n = cur.fetchone()[0]
        print("==", t, "rows", n)
        print(", ".join(f"{c}:{d}" for c, d in cols))
        if "--samples" in sys.argv:
            pass

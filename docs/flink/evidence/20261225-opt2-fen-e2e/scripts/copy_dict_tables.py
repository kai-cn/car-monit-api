#!/usr/bin/env python3
"""将 jl_data01 中的字典/基础数据表按公共列复制到 carmonit（目标表为空时才复制）。"""
import psycopg
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
TABLES = [
    'car_info', 'ods_szdn_gantry', 'ods_szdn_gantry_ip', 'ods_szdn_section',
    'ods_szdn_service', 'ods_szdn_toll', 'ods_szdn_toll_station_ip',
    'ods_yhgl_v_base_org', 'zdata_location_dict',
    'dwd_lczt_fwqjcxx', 'dwd_lczt_sfsjcxx', 'dwd_lczt_sfzjcxx',
]
conn = psycopg.connect(**PG, autocommit=False)
cur = conn.cursor()
for t in TABLES:
    cur.execute("""select column_name from information_schema.columns
                   where table_schema='carmonit' and table_name=%s""", (t,))
    dst = {r[0] for r in cur.fetchall()}
    cur.execute("""select column_name from information_schema.columns
                   where table_schema='jl_data01' and table_name=%s""", (t,))
    src = {r[0] for r in cur.fetchall()}
    cols = sorted(dst & src)
    if not cols:
        print(f'[skip] {t}: no common cols')
        continue
    cur.execute(f'select count(*) from carmonit."{t}"')
    existing = cur.fetchone()[0]
    if existing > 0:
        print(f'[skip] {t}: already {existing} rows')
        continue
    collist = ','.join(f'"{c}"' for c in cols)
    cur.execute(f'insert into carmonit."{t}" ({collist}) select {collist} from jl_data01."{t}"')
    print(f'[copy] {t}: {cur.rowcount} rows ({len(cols)} cols)')
conn.commit()

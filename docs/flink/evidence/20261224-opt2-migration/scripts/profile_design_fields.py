#!/usr/bin/env python3
"""对被省略/疑似遗漏字段做取值画像：类型、长度/数值范围、distinct、样例，用于重新字段设计。"""
import csv
import json
import os
import sys

import psycopg

HERE = os.path.dirname(os.path.abspath(__file__))
EVID = os.path.dirname(HERE)
MATRIX = os.path.join(EVID, "field_diff_matrix.csv")

CONN = dict(host="127.0.0.1", port=5433, user="postgres", password="pg-test-2026",
            dbname="traffic", client_encoding="UTF8", options="-c search_path=jl_data01")

rows = [r for r in csv.DictReader(open(MATRIX, encoding="utf-8-sig"))
        if r["category"] in ("omitted", "unmapped")]

out = []
with psycopg.connect(**CONN) as conn, conn.cursor() as cur:
    for r in rows:
        t, c = r["table"], r["legacy_column"]
        cur.execute("""SELECT data_type, character_maximum_length, numeric_precision, numeric_scale
                       FROM information_schema.columns
                       WHERE table_schema='jl_data01' AND table_name=%s AND column_name=%s""",
                    (t + "_legacy", c))
        dtype, clen, nprec, nscale = cur.fetchone()
        cur.execute(f'SELECT count("{c}"), count(DISTINCT "{c}") FROM jl_data01."{t}_legacy"')
        nn, nd = cur.fetchone()
        info = {"table": t, "column": c, "category": r["category"], "data_type": dtype,
                "char_len": clen, "num_precision": nprec, "num_scale": nscale,
                "non_null": nn, "distinct": nd}
        if dtype in ("character varying", "text", "character", "ARRAY", "USER-DEFINED"):
            cur.execute(f'''SELECT max(length("{c}"::text)), min(length("{c}"::text))
                            FROM jl_data01."{t}_legacy" WHERE "{c}" IS NOT NULL''')
            mx, mn = cur.fetchone()
            info["max_len"] = mx
            info["min_len"] = mn
        if dtype in ("smallint", "integer", "bigint", "numeric", "double precision"):
            cur.execute(f'SELECT min("{c}"), max("{c}") FROM jl_data01."{t}_legacy"')
            info["min"], info["max"] = cur.fetchone()
        cur.execute(f'''SELECT DISTINCT "{c}"::text FROM jl_data01."{t}_legacy"
                        WHERE "{c}" IS NOT NULL LIMIT 3''')
        info["samples"] = [x[0][:80] for x in cur.fetchall()]
        out.append(info)

json.dump(out, sys.stdout, ensure_ascii=False, indent=1, default=str)

#!/usr/bin/env python3
"""插入 3 条黄色车牌门架抓拍测试行（无对应门架交易流水），用于验证可疑车辆 API→backend 链路。"""
import json, uuid, psycopg

DSN = "host=127.0.0.1 port=5433 dbname=traffic user=postgres password=pg-test-2026"
PLATE = "赣A9T25T"
MARK_ID_PREFIX = "90000000000000025"

with psycopg.connect(DSN) as conn:
    with conn.cursor() as cur:
        cur.execute("select column_name from information_schema.columns where table_schema='jl_data01' and table_name='ods_rt_szdn_snapshot_flow_addcode' order by ordinal_position")
        cols = [r[0] for r in cur.fetchall()]
        cur.execute("""
            select s.* from jl_data01.ods_rt_szdn_snapshot_flow_addcode s
            join jl_data01.ods_szdn_gantry g on g.gantry_code = s.gantrycode
            where s.platecolor='黄色' and s.snapshottime >= '2026-12-25 00:00:00'
              and s.sectioncode is not null and g.is_virtual='0'
            order by s.snapshottime limit 1
        """)
        tpl = dict(zip(cols, cur.fetchone()))
        cur.execute("delete from jl_data01.ods_rt_szdn_snapshot_flow_addcode where big_id like %s", (MARK_ID_PREFIX + "%",))
        inserted = []
        for i, hm in enumerate([("10", "00"), ("10", "05"), ("10", "10")], start=1):
            row = dict(tpl)
            ts = "2026-12-25 %s:%s:00" % hm
            row["big_id"] = MARK_ID_PREFIX + str(i).zfill(3)
            row["platenumber"] = PLATE
            row["platecolor"] = "黄色"
            row["platecolorcode"] = 2
            row["snapshottime"] = ts
            row["receivedtime"] = ts
            row["loadtime"] = ts
            row["datauuid"] = str(uuid.uuid4())
            use_cols = list(row.keys())
            sql = "insert into jl_data01.ods_rt_szdn_snapshot_flow_addcode (" + ",".join('"%s"' % c for c in use_cols) + ") values (" + ",".join(["%s"] * len(use_cols)) + ")"
            cur.execute(sql, [row[c] for c in use_cols])
            inserted.append({"big_id": row["big_id"], "datauuid": row["datauuid"], "snapshottime": ts, "gantrycode": row["gantrycode"], "sectioncode": row["sectioncode"]})
        conn.commit()
        print(json.dumps({"plate": PLATE, "inserted": inserted}, ensure_ascii=False))

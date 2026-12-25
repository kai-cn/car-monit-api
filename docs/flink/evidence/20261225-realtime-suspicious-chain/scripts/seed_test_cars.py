#!/usr/bin/env python3
"""在 carmonit.car_info 中复制模板行插入实时轨迹联调测试重点车辆（仅 test DB，remark 标记可清理）。"""
import json, uuid, psycopg

DSN = "host=127.0.0.1 port=5433 dbname=traffic user=postgres password=pg-test-2026"
PLATES = ["浙FFBN8N", "粤DGS16V", "赣G35C0A"]
MARK = "20261225实时轨迹联调测试"

with psycopg.connect(DSN) as conn:
    with conn.cursor() as cur:
        cur.execute("select column_name from information_schema.columns where table_schema='carmonit' and table_name='car_info' order by ordinal_position")
        cols = [r[0] for r in cur.fetchall()]
        cur.execute("select * from carmonit.car_info where car_no='赣AK7388' limit 1")
        tpl = cur.fetchone()
        if not tpl:
            cur.execute("select * from carmonit.car_info limit 1")
            tpl = cur.fetchone()
        tpl = dict(zip(cols, tpl))
        inserted = []
        for plate in PLATES:
            cur.execute("select id from carmonit.car_info where car_no=%s", (plate,))
            if cur.fetchone():
                print("exists", plate)
                continue
            row = dict(tpl)
            row["id"] = str(uuid.uuid4()).replace("-", "")
            row["car_no"] = plate
            row["status"] = "0"
            row["last_pass_longitude"] = None
            row["last_pass_latitude"] = None
            row["last_pass_type"] = None
            row["last_pass_time"] = None
            row["last_pass_address"] = None
            row["last_pass_picture"] = None
            row["track_id"] = None
            row["track_josn"] = None
            row["gantry_code"] = None
            row["road_code"] = None
            row["road_name"] = None
            row["section_code"] = None
            row["road_section_id"] = None
            row["road_section_name"] = None
            row["toll_code"] = None
            row["toll_name"] = None
            row["remark"] = MARK
            use_cols = list(row.keys())
            placeholders = ",".join(["%s"] * len(use_cols))
            sql = "insert into carmonit.car_info (" + ",".join('"%s"' % c for c in use_cols) + ") values (" + placeholders + ")"
            cur.execute(sql, [row[c] for c in use_cols])
            inserted.append({"id": row["id"], "car_no": plate})
        conn.commit()
        print(json.dumps({"inserted": inserted, "mark": MARK}, ensure_ascii=False))

#!/usr/bin/env python3
"""对 jl_data01.ods_lwzxsfsj_fee_records_01 做确定性变更（UPDATE x2 / INSERT x1 / DELETE x1），
并把变更前后的行快照写入 JSON 证据文件。"""
import json, sys, datetime
import psycopg

DSN = dict(host="127.0.0.1", port=5433, user="postgres", password="pg-test-2026", dbname="traffic")

UPD = [  # (big_id, updates)
    (395626094235369555, {"fee": 144, "pay_fee": 134}),
    (395626204381986900, {"plate": "赣EDW7Z9", "fee": 20, "pay_fee": 20}),
]
DEL_ID = 395626538693181558
INS_ID = 990000000000000001

COLS = "big_id, transtime, plate, plate_color, gantry_id, fee, pay_fee, discount_fee, trans_fee, trans_type, trade_type, vehicle_class, vehicle_type, cid"

def row(cur, big_id):
    cur.execute(f"select {COLS} from jl_data01.ods_lwzxsfsj_fee_records_01 where big_id=%s", (big_id,))
    r = cur.fetchone()
    if not r:
        return None
    return {k: (v.isoformat() if isinstance(v, (datetime.datetime, datetime.date)) else v) for k, v in zip([c.strip() for c in COLS.split(",")], r)}

def main():
    out = {"before": {}, "after": {}, "changes": {}}
    with psycopg.connect(**DSN, autocommit=True) as conn:
        with conn.cursor() as cur:
            for bid, _ in UPD:
                out["before"][str(bid)] = row(cur, bid)
            out["before"][str(DEL_ID)] = row(cur, DEL_ID)
            out["before"][str(INS_ID)] = row(cur, INS_ID)
            for bid, upd in UPD:
                sets = ", ".join(f"{k}=%s" for k in upd)
                cur.execute(f"update jl_data01.ods_lwzxsfsj_fee_records_01 set {sets} where big_id=%s", list(upd.values()) + [bid])
                out["changes"][str(bid)] = {"op": "UPDATE", "rowcount": cur.rowcount, "set": upd}
            cur.execute(
                """insert into jl_data01.ods_lwzxsfsj_fee_records_01
                   (big_id, transtime, plate, plate_color, gantry_id, fee, pay_fee, discount_fee, trans_fee,
                    trans_type, trade_type, vehicle_class, vehicle_type, cid)
                   values (%s,'2025-11-30 12:30:00','赣TEST01',1,525,100,95,5,100,1,1,1,1,'cdc-e2e-test-0001')""",
                (INS_ID,))
            out["changes"][str(INS_ID)] = {"op": "INSERT", "rowcount": cur.rowcount}
            cur.execute("delete from jl_data01.ods_lwzxsfsj_fee_records_01 where big_id=%s", (DEL_ID,))
            out["changes"][str(DEL_ID)] = {"op": "DELETE", "rowcount": cur.rowcount}
            for bid, _ in UPD:
                out["after"][str(bid)] = row(cur, bid)
            out["after"][str(INS_ID)] = row(cur, INS_ID)
            out["after"][str(DEL_ID)] = row(cur, DEL_ID)
    out["ts"] = datetime.datetime.now().isoformat()
    print(json.dumps(out, ensure_ascii=False, indent=1))

if __name__ == "__main__":
    main()

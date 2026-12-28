#!/usr/bin/env python3
"""CDC→ES 完整性验证：fee 表 UPDATE / INSERT / DELETE 各一次，记录前后快照。"""
import json, datetime
import psycopg

DSN = dict(host="127.0.0.1", port=5433, user="postgres", password="pg-test-2026", dbname="traffic")
COLS = ("big_id, transtime, entime, plate, plate_color, gantry_id, fee, pay_fee, discount_fee, "
        "trans_fee, cid, deal_status, pass_state")

def row(cur, big_id):
    cur.execute(f"select {COLS} from jl_data01.ods_lwzxsfsj_fee_records_01 where big_id=%s", (big_id,))
    r = cur.fetchone()
    if not r:
        return None
    return {k.strip(): (v.isoformat() if isinstance(v, (datetime.datetime, datetime.date)) else v)
            for k, v in zip(COLS.split(","), r)}

def main():
    out = {"before": {}, "after": {}, "changes": {}}
    with psycopg.connect(**DSN, autocommit=True) as conn:
        with conn.cursor() as cur:
            cur.execute("""select big_id from jl_data01.ods_lwzxsfsj_fee_records_01
                           where transtime = '2025-11-30 12:00:00' and plate is not null
                           and big_id not in (395626094235369555,395626204381986900,395626538693181558)
                           order by big_id limit 1""")
            del_id = cur.fetchone()[0]
            upd_id = 990000000000000001
            ins_id = 990000000000000002
            for bid in (upd_id, ins_id, del_id):
                out["before"][str(bid)] = row(cur, bid)

            cur.execute("""update jl_data01.ods_lwzxsfsj_fee_records_01
                           set fee=110, pay_fee=105, discount_fee=5, plate='赣TEST01', plate_color=1,
                               gantry_id=525, entime='2025-11-30 12:25:00'
                           where big_id=%s""", (upd_id,))
            out["changes"][str(upd_id)] = {"op": "UPDATE", "rowcount": cur.rowcount}

            cur.execute("""insert into jl_data01.ods_lwzxsfsj_fee_records_01
                (big_id, transtime, entime, plate, plate_color, gantry_id, fee, pay_fee, discount_fee,
                 trans_fee, trans_type, trade_type, vehicle_class, vehicle_type, deal_status, pass_state, cid)
                values (%s,'2025-11-30 12:45:00','2025-11-30 12:40:00','赣TEST02',1,525,200,190,10,200,1,1,1,1,1,1,'cdc-e2e-test-0002')""",
                (ins_id,))
            out["changes"][str(ins_id)] = {"op": "INSERT", "rowcount": cur.rowcount}

            cur.execute("delete from jl_data01.ods_lwzxsfsj_fee_records_01 where big_id=%s", (del_id,))
            out["changes"][str(del_id)] = {"op": "DELETE", "rowcount": cur.rowcount}

            for bid in (upd_id, ins_id, del_id):
                out["after"][str(bid)] = row(cur, bid)
    out["ts"] = datetime.datetime.now().isoformat()
    print(json.dumps(out, ensure_ascii=False, indent=1))

if __name__ == "__main__":
    main()

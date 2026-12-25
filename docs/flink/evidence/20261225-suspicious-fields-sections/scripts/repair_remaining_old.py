#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""补齐全表剩余历史行的 car_type/car_vehicle/car_num/pass_type 及 track_josn，并把货车客标备注中的原始码换成中文标签。"""
import json
import os
import subprocess

ENV = dict(os.environ, PGPASSWORD=os.environ.get("PGPASSWORD", "pg-test-2026"))
OUT_DIR = os.path.dirname(os.path.abspath(__file__))
P = ["psql", "-h", "127.0.0.1", "-p", "5433", "-U", "postgres", "-d", "traffic", "-v", "ON_ERROR_STOP=1", "-At", "-q"]

def sql(s):
    r = subprocess.run(P + ["-c", s], env=ENV, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(r.stderr)
    return r.stdout.strip()

def q(v):
    return "$Q$" + str(v) + "$Q$"

sql("DO $DO$ BEGIN IF to_regclass('carmonit.car_suspicious_bak_20261225_other') IS NULL THEN "
    "CREATE TABLE carmonit.car_suspicious_bak_20261225_other AS "
    "SELECT * FROM carmonit.car_suspicious WHERE del_flag='0' AND (car_type='99' OR car_type IS NULL OR car_vehicle='99' "
    "OR car_vehicle IS NULL OR car_num IS NULL OR pass_type IS NULL OR pass_type='' OR remark LIKE '%（__）%'); END IF; END $DO$;")

# car_type 字典标签映射
ct_labels = dict(line.split("|", 1) for line in sql(
    "SELECT dict_value||'|'||dict_label FROM carmonit.sys_dict_data WHERE dict_type='car_type' AND status='0'"
).splitlines() if "|" in line)

rows = json.loads(sql(
    "SELECT coalesce(json_agg(row_to_json(t)), '[]'::json) FROM ("
    " SELECT id, car_type, car_vehicle, car_num, pass_type, track_josn FROM carmonit.car_suspicious"
    " WHERE del_flag='0' AND (car_type='99' OR car_type IS NULL OR car_vehicle='99' OR car_vehicle IS NULL"
    " OR car_num IS NULL OR pass_type IS NULL OR pass_type='' OR remark LIKE '%（__）%')"
    ") t"
) or "[]")

upd = []
for r in rows:
    tj = json.loads(r["track_josn"]) if r["track_josn"] else None
    if not isinstance(tj, dict):
        tj = {"tracks": {}, "trailList": []}
    tr = tj.get("tracks") or {}
    raw_vt = str(tr.get("envehicletype") or "")
    ax = tr.get("enaxlecount") or tr.get("carNum")
    ax = int(ax) if ax else 2
    mapping = {"9": ("1", "1"), "11": ("2", "1"), "20": ("3", "1"), "30": ("11", "2"), "31": ("13", "2")}
    if raw_vt in mapping:
        ct, cv = mapping[raw_vt]
    else:
        ct = r["car_type"] if r["car_type"] and r["car_type"] != "99" else "1"
        cv = r["car_vehicle"] if r["car_vehicle"] and r["car_vehicle"] != "99" else ("1" if ct in list("1234") else "2")
    pass_type = r["pass_type"] if r["pass_type"] else "无通行介质"
    tr["envehicletype"] = ct
    tr["enaxlecount"] = ax
    tr["carNum"] = ax
    tr["passType"] = pass_type
    tj["tracks"] = tr
    tj_str = json.dumps(tj, ensure_ascii=False, separators=(",", ":"))

    # 替换 remark 中形如 （12） 的编码为中文标签
    import re
    remark_fix = None
    remark_set = ""
    cur_remark = sql("SELECT remark FROM carmonit.car_suspicious WHERE id=" + q(r["id"]))
    new_remark = re.sub(r"（([0-9]{1,2})）", lambda m: "（" + ct_labels.get(m.group(1), m.group(1)) + "）", cur_remark)
    if new_remark != cur_remark:
        remark_set = ", remark=" + q(new_remark)

    upd.append(
        "UPDATE carmonit.car_suspicious SET car_type=%s, car_vehicle=%s, car_num=%d, pass_type=%s, track_josn=%s%s WHERE id=%s;" % (
            q(ct), q(cv), ax, q(pass_type), q(tj_str), remark_set, q(r["id"])
        )
    )

fpath = os.path.join(OUT_DIR, "repair_remaining_old.sql")
with open(fpath, "w", encoding="utf-8") as f:
    f.write("BEGIN;\n" + "\n".join(upd) + "\nCOMMIT;\n")
r = subprocess.run(["psql", "-h", "127.0.0.1", "-p", "5433", "-U", "postgres", "-d", "traffic", "-v", "ON_ERROR_STOP=1", "-q", "-f", fpath],
                   env=ENV, capture_output=True, text=True)
if r.returncode != 0:
    raise RuntimeError(r.stderr)
print("repaired remaining rows:", len(rows))
print("after check:", sql("SELECT count(*) FROM carmonit.car_suspicious WHERE del_flag='0' AND (car_type='99' OR car_vehicle='99' OR car_num IS NULL OR pass_type IS NULL OR pass_type='' OR gantryt_station ~ '^[A-Z]')"))

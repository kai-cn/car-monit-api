#!/usr/bin/env python3
"""验证重设计后 130 个（省略 116 + 疑似遗漏 14）字段全部有明确落点，并导出对照 CSV。"""
import csv
import os
import sys
from collections import Counter

import psycopg

HERE = os.path.dirname(os.path.abspath(__file__))
EVID = os.path.dirname(HERE)
SQLDIR = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(EVID)))),
                      "pro-business-api", "src", "main", "resources", "sql", "opt2")
sys.path.insert(0, SQLDIR)
from validate_opt2 import EXT_SPECS  # noqa: E402

EXT_LOOKUP = {}
for _t, (_esh, _nc, _cm) in EXT_SPECS.items():
    for _ecol, (_lcol, _k) in _cm.items():
        EXT_LOOKUP[(_t, _lcol)] = f"{_t}_ext|{_ecol}"
DESIGN_DIR = os.path.join(EVID, "design")

CONN = dict(host=os.environ.get("PGHOST", "127.0.0.1"), port=5433, user="postgres",
            password="pg-test-2026", dbname=os.environ.get("PGDATABASE", "opt2_design"),
            client_encoding="UTF8", options="-c search_path=jl_data01")

# 主表新增目标：legacy 表 -> {legacy 列: (opt2 主表列, 类型说明)}
MAIN_MAP = {
    "ods_rt_szdn_snapshot_flow_addcode": {"snappicturepath": ("snap_picture_path", "varchar(512)")},
    "ods_rt_szdn_snapshot_flow_stationcapture_addcode": {"snappicturepath": ("snap_picture_path", "varchar(512)")},
    "ods_rt_szdn_snapshot_flow_provcapture_addcode": {
        "specialvehicle": ("special_vehicle", "smallint"),
        "sidescenetypecode": ("side_scene_type", "smallint"),
        "headscenetypecode": ("head_scene_type", "smallint"),
        "headimage": ("head_image", "varchar(256)"),
        "plateimage": ("plate_image", "varchar(256)"),
        "sideimage": ("side_image", "varchar(256)"),
    },
    "ods_lwzxsfsj_fee_records_01": {
        "vehicleclass": ("vehicle_class", "smallint"),
        "vehicletype": ("vehicle_type", "smallint"),
        "transfee": ("trans_fee", "integer（元，round 整数化）"),
        "terminalno": ("terminal_no", "bigint（hex→bit(48)）"),
        "terminaltransno": ("terminal_trans_no", "bigint（hex→bit(48)）"),
        "enlanetype": ("entry_lane_type", "smallint（hex→int）"),
        "cid": ("cid", "varchar(36)"),
    },
    "ods_lwzxsfsj_fee_station_exit_01": {
        "enaxlecount": ("en_axle_count", "smallint"),
        "obuid": ("obu_id", "integer（经 dim_obu）"),
    },
    "ods_szdn_province_border_vehicle_weight_newstructure": {
        "weighingImagesArry": ("weighing_images", "jsonb"),
    },
}

# 文本与码同时存在时，文本由码表反查（落点为码列 + opt2_code_map）
CODE_MAP_TEXT = {
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "sidescenetype"): ("side_scene_type", "side_scene_type smallint + opt2_code_map(domain=side_scene_type)"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "headscenetype"): ("head_scene_type", "head_scene_type smallint + opt2_code_map(domain=head_scene_type)"),
}

rows_in = list(csv.DictReader(open(os.path.join(EVID, "field_diff_matrix.csv"), encoding="utf-8-sig")))
targets = [r for r in rows_in if r["category"] in ("omitted", "unmapped")]

out = []
missing = []
with psycopg.connect(**CONN) as conn, conn.cursor() as cur:
    def has_col(table, col):
        cur.execute("""SELECT 1 FROM information_schema.columns
                       WHERE table_schema='jl_data01' AND table_name=%s AND column_name=%s""", (table, col))
        return cur.fetchone() is not None

    for r in targets:
        t, c, cat = r["table"], r["legacy_column"], r["category"]
        if c in MAIN_MAP.get(t, {}):
            col, typ = MAIN_MAP[t][c]
            ok = has_col(t, col)
            kind = "main" if c not in ("sidescenetypecode", "headscenetypecode") else "main"
            target_str = f"{t}.{col} ({typ})"
            if not ok:
                missing.append((t, c, target_str))
        elif (t, c) in CODE_MAP_TEXT:
            col, desc = CODE_MAP_TEXT[(t, c)]
            ok = has_col(t, col)
            kind = "main_code_map"
            target_str = f"{t} -> {desc}"
            if not ok:
                missing.append((t, c, target_str))
        else:
            # 扩展表：按命名规则匹配？显式查 4 张 ext 表中含 legacy 来源注释的列不可靠，改为显式映射表
            kind = "ext"
            target_str = EXT_LOOKUP.get((t, c), "")
            if not target_str:
                missing.append((t, c, "NO EXT MAPPING"))
                out.append({"table": t, "column": c, "orig_category": cat, "kind": "ext", "target": target_str, "exists": False})
                continue
            etab, ecol = target_str.split("|")
            ok = has_col(etab, ecol)
            target_str = f"{etab}.{ecol}"
        out.append({"table": t, "column": c, "orig_category": cat, "kind": kind, "target": target_str, "exists": ok})
        if not ok and (t, c) not in missing:
            missing.append((t, c, target_str))

with open(os.path.join(DESIGN_DIR, "redesign_coverage.csv"), "w", encoding="utf-8-sig", newline="") as f:
    w = csv.DictWriter(f, fieldnames=["table", "column", "orig_category", "kind", "target", "exists"])
    w.writeheader()
    w.writerows(out)

print(f"total={len(out)} exists={sum(1 for r in out if r['exists'])} missing={len(missing)}")
from collections import Counter
print("by kind:", Counter(r["kind"] for r in out))
if missing:
    for m in missing:
        print("MISSING", m)
else:
    print("ALL 130 COVERED OK")

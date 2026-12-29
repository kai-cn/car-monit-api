#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
对比 legacy SQL 中 ODS 基础表 code 与流水种子 code，检验 ODS 基础数据是否缺少。

用法：
  python3 check_legacy_ods_coverage.py docs/jl_data01-26-02-11.sql

输出：各基础表行数/去重数、流水各 code 字段的缺失集合与受影响行数。
只读解析 SQL 文本，不连数据库。
"""
import collections
import re
import sys

PATH = sys.argv[1] if len(sys.argv) > 1 else "docs/jl_data01-26-02-11.sql"

TABLES = [
    "ods_szdn_gantry", "ods_szdn_toll", "ods_szdn_section", "ods_szdn_service",
    "ods_szdn_gantry_ip", "ods_szdn_toll_station_ip", "ods_yhgl_v_base_org",
    "zdata_location_dict",
    "ods_lwzxsfsj_fee_records_01", "ods_lwzxsfsj_fee_station_enter_01",
    "ods_lwzxsfsj_fee_station_exit_01", "ods_rt_szdn_snapshot_flow_addcode",
    "zdata_trail_fitting", "zdata_trail_tracks",
]


def split_vals(body):
    vals, cur, inq, i, n = [], "", False, 0, len(body)
    while i < n:
        ch = body[i]
        if inq:
            if ch == "'":
                if i + 1 < n and body[i + 1] == "'":
                    cur += "'"
                    i += 2
                    continue
                inq = False
                i += 1
                continue
            cur += ch
            i += 1
            continue
        if ch == "'":
            inq = True
            i += 1
            continue
        if ch == ",":
            vals.append(cur.strip())
            cur = ""
            i += 1
            continue
        cur += ch
        i += 1
    vals.append(cur.strip())
    return vals


def norm(v):
    v = v.strip()
    if v.startswith("'") and v.endswith("'"):
        v = v[1:-1]
    return None if v in ("NULL", "") else v


def load(path):
    cols, cur = {}, None
    with open(path, encoding="utf-8", errors="ignore") as f:
        for line in f:
            m = re.match(r'CREATE TABLE "jl_data01"\."([^"]+)" \(', line)
            if m:
                cur = m.group(1) if m.group(1) in TABLES else None
                if cur:
                    cols[cur] = []
                continue
            if cur:
                s = line.strip()
                if s == ")" or s.startswith(");"):
                    cur = None
                    continue
                m = re.match(r'"([^"]+)"\s+', s)
                if m:
                    cols[cur].append(m.group(1))
    idx = {t: {c: i for i, c in enumerate(cs)} for t, cs in cols.items()}
    rows = {t: [] for t in TABLES}
    pre = {t: 'INSERT INTO "jl_data01"."%s" VALUES (' % t for t in TABLES}
    with open(path, encoding="utf-8", errors="ignore") as f:
        for line in f:
            for t, pr in pre.items():
                if line.startswith(pr):
                    body = line[len(pr):].strip()
                    if body.endswith(");"):
                        body = body[:-2]
                    v = split_vals(body)
                    if len(v) == len(cols[t]):
                        rows[t].append(v)
                    break
    return cols, idx, rows


def main():
    cols, idx, rows = load(PATH)
    print("input=%s" % PATH)

    def vals(t, c):
        i = idx[t][c]
        return [norm(r[i]) for r in rows[t] if norm(r[i]) is not None]

    def setv(t, c):
        return set(vals(t, c))

    print("\n=== 1. ODS/字典基础表 ===")
    for t, c in [
        ("ods_szdn_gantry", "gantry_code"), ("ods_szdn_gantry", "hex_code"),
        ("ods_szdn_toll", "toll_code"), ("ods_szdn_toll", "state_code"),
        ("ods_szdn_toll", "hex_code"), ("ods_szdn_section", "section_code"),
        ("ods_szdn_service", "service_code"), ("ods_yhgl_v_base_org", "org_code"),
        ("zdata_location_dict", "standard_code"), ("zdata_location_dict", "raw_code"),
    ]:
        v = vals(t, c)
        print("%-24s %-14s rows=%-5d distinct=%-5d" % (t, c, len(v), len(set(v))))

    gantry = setv("ods_szdn_gantry", "gantry_code")
    gantry_hex = setv("ods_szdn_gantry", "hex_code")
    gantry_merge = setv("ods_szdn_gantry", "gantry_code_merge")
    toll = setv("ods_szdn_toll", "toll_code")
    toll_state = setv("ods_szdn_toll", "state_code")
    toll_merge = setv("ods_szdn_toll", "toll_code_merge")
    toll_hex = setv("ods_szdn_toll", "hex_code")
    loc_std = setv("zdata_location_dict", "standard_code")

    print("\n=== 2. 收费流水 fee_records ===")
    fee_rows = rows["ods_lwzxsfsj_fee_records_01"]
    fi = idx["ods_lwzxsfsj_fee_records_01"]
    miss_gid, miss_ghex = collections.Counter(), collections.Counter()
    gid_ok_hex_miss = 0
    for r in fee_rows:
        gid = norm(r[fi["gantryid"]])
        hx = norm(r[fi["gantryhex"]])
        if gid and gid not in gantry:
            miss_gid[gid] += 1
        if hx and hx not in gantry_hex:
            miss_ghex[hx] += 1
        if gid in gantry and hx and hx not in gantry_hex:
            gid_ok_hex_miss += 1
    print("fee.gantryid 缺失 ODS gantry_code: distinct=%d rows=%d %s"
          % (len(miss_gid), sum(miss_gid.values()), dict(miss_gid)))
    print("fee.gantryhex 缺失 ODS gantry.hex_code: distinct=%d rows=%d %s"
          % (len(miss_ghex), sum(miss_ghex.values()), dict(miss_ghex)))
    print("fee.gantryid 存在但 ODS hex_code 缺失的行数=%d" % gid_ok_hex_miss)
    eh = set(vals("ods_lwzxsfsj_fee_records_01", "entollstationhex"))
    print("fee.entollstationhex distinct=%d，命中 ODS toll.hex_code=%d（ODS toll.hex_code 仅 %d 个）"
          % (len(eh), len(eh & toll_hex), len(toll_hex)))

    print("\n=== 3. 出入口/轨迹站编码 vs ods_szdn_toll.state_code ===")
    for label, t, c in [
        ("fee_station_enter.entollstationid", "ods_lwzxsfsj_fee_station_enter_01", "entollstationid"),
        ("fee_station_exit.entollstationid", "ods_lwzxsfsj_fee_station_exit_01", "entollstationid"),
        ("fee_station_exit.extollstationid", "ods_lwzxsfsj_fee_station_exit_01", "extollstationid"),
        ("trail_fitting.entollstationid", "zdata_trail_fitting", "entollstationid"),
        ("trail_fitting.extollstationid", "zdata_trail_fitting", "extollstationid"),
    ]:
        v = vals(t, c)
        missing = set(v) - toll_state
        rows_missing = sum(1 for x in v if x not in toll_state)
        in_gantry = missing & (gantry | gantry_merge)
        in_loc = missing & loc_std
        invalid = {x for x in missing if x in ("-1", "0")}
        other = missing - in_gantry - in_loc - invalid
        print("%s: rows=%d distinct=%d 命中 state_code=%d 缺失 distinct=%d rows=%d"
              % (label, len(v), len(set(v)), len(set(v) & toll_state), len(missing), rows_missing))
        if missing:
            print("  missing=%s" % sorted(missing)[:20])
            print("  分类: invalid=%d gantry=%d loc_std=%d other=%d"
                  % (len(invalid), len(in_gantry), len(in_loc), len(other)))

    print("\n=== 4. 抓拍 snapshot code ===")
    for c, target, label in [
        ("gantrycode", gantry, "gantry_code"),
        ("hexcode", gantry_hex, "gantry_hex"),
        ("sectioncode", setv("ods_szdn_section", "section_code"), "section_code"),
        ("tollcode", toll, "toll_code"),
        ("orgcode", setv("ods_yhgl_v_base_org", "org_code"), "org_code"),
        ("roadcode", setv("ods_szdn_section", "road_code"), "section.road_code"),
    ]:
        v = vals("ods_rt_szdn_snapshot_flow_addcode", c)
        missing = set(v) - target
        print("snapshot.%s->%s: rows=%d distinct=%d missing_distinct=%d rows_missing=%d"
              % (c, label, len(v), len(set(v)), len(missing),
                 sum(1 for x in v if x not in target)))

    print("\n=== 5. 轨迹 location code vs zdata_location_dict ===")
    loc_all = loc_std | setv("zdata_location_dict", "raw_code")
    for c in ["enter_locationcode", "exit_locationcode"]:
        v = vals("zdata_trail_tracks", c)
        missing = set(v) - loc_all
        print("trail_tracks.%s: rows=%d distinct=%d missing_distinct=%d rows_missing=%d"
              % (c, len(v), len(set(v)), len(missing), sum(1 for x in v if x not in loc_all)))

    print("\n=== 6. 结构性缺口 ===")
    print("ODS 无 road 主表：ods_szdn_road 不存在；snapshot.roadcode 依赖 ods_szdn_section.road_code")
    print("ODS 无 OBU 主表；fee_records.obusn 为交易级字段，不应从 seed 建 dim_obu")
    print("ods_szdn_service 行数=%d，distinct service_code=%d（有重复行）"
          % (len(rows["ods_szdn_service"]), len(setv("ods_szdn_service", "service_code"))))


if __name__ == "__main__":
    main()

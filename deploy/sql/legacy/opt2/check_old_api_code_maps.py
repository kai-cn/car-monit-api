#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
按 1 年前 API（193b14c3，feat:拓展和优化 之前）的 code map 口径，复核 ODS 基础表映射缺失。

旧 API 实际使用的 code map 键（见 193b14c3 代码）：
  - station_info  ods_szdn_toll          : toll_code + state_code_merge
  - station_ip    ods_szdn_toll_station_ip: ip + toll_code (+ 前缀/站名)
  - gantry_ip     ods_szdn_gantry_ip     : id + gantry_code (+ 前缀)
  - dev_post      zdata_location_dict    : raw_code
  - SECTION_ROAD_MAP ods_szdn_section    : section_code
  - SQL 直连      fee.gantryid = ods_szdn_gantry.gantry_code
                  zdata_trail_fitting.entollstationid/extollstationid = ods_szdn_toll.toll_code（仅 jiandong 过滤）

用法：
  python3 check_old_api_code_maps.py docs/jl_data01-26-02-11.sql
"""
import collections
import re
import sys

PATH = sys.argv[1] if len(sys.argv) > 1 else "docs/jl_data01-26-02-11.sql"
TABLES = [
    "ods_szdn_gantry", "ods_szdn_toll", "ods_szdn_section", "ods_szdn_service",
    "ods_yhgl_v_base_org",
    "zdata_location_dict",
    "ods_lwzxsfsj_fee_records_01", "ods_lwzxsfsj_fee_station_enter_01",
    "ods_lwzxsfsj_fee_station_exit_01", "zdata_trail_fitting",
    "zdata_trail_tracks", "ods_rt_szdn_snapshot_flow_addcode",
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

    gantry = setv("ods_szdn_gantry", "gantry_code")
    gantry_merge = setv("ods_szdn_gantry", "gantry_code_merge")
    gantry_hex = setv("ods_szdn_gantry", "hex_code")
    toll_code = setv("ods_szdn_toll", "toll_code")
    toll_state = setv("ods_szdn_toll", "state_code")
    toll_state_merge = setv("ods_szdn_toll", "state_code_merge")
    toll_hex = setv("ods_szdn_toll", "hex_code")
    loc_raw = setv("zdata_location_dict", "raw_code")
    loc_std = setv("zdata_location_dict", "standard_code")
    section_code = setv("ods_szdn_section", "section_code")

    # 旧 API 实际内存 map 键
    old_toll_map = toll_code | toll_state_merge
    old_gantry_map = gantry  # selectOdsSzdnGantryMap 只按 gantry_code
    old_location_map = loc_raw  # getRedisList 只按 raw_code

    print("\n=== 1. 旧 API 内存 map 规模 ===")
    print("station_info (toll_code ∪ state_code_merge) = %d" % len(old_toll_map))
    print("gantry_ip/selectOdsSzdnGantryMap (gantry_code) = %d" % len(old_gantry_map))
    print("dev_post (zdata_location_dict.raw_code) = %d" % len(old_location_map))
    print("SECTION_ROAD_MAP (section_code) = %d" % len(section_code))
    print("state_code=%d distinct, state_code_merge=%d distinct, 仅 state_code 有=%s"
          % (len(toll_state), len(toll_state_merge), sorted(toll_state - toll_state_merge)))

    print("\n=== 2. 旧 API 收费站 map 命中（toll_code ∪ state_code_merge） ===")
    for label, t, c in [
        ("fee_station_enter.entollstationid", "ods_lwzxsfsj_fee_station_enter_01", "entollstationid"),
        ("fee_station_exit.entollstationid", "ods_lwzxsfsj_fee_station_exit_01", "entollstationid"),
        ("fee_station_exit.extollstationid", "ods_lwzxsfsj_fee_station_exit_01", "extollstationid"),
        ("trail_fitting.entollstationid", "zdata_trail_fitting", "entollstationid"),
        ("trail_fitting.extollstationid", "zdata_trail_fitting", "extollstationid"),
    ]:
        v = vals(t, c)
        missing = set(v) - old_toll_map
        rows_missing = sum(1 for x in v if x not in old_toll_map)
        in_gantry = missing & (gantry | gantry_merge)
        in_loc = missing & loc_std
        invalid = {x for x in missing if x in ("-1", "0")}
        other = missing - in_gantry - in_loc - invalid
        print("%s: rows=%d distinct=%d hit=%d missing_distinct=%d rows_missing=%d"
              % (label, len(v), len(set(v)), len(set(v) & old_toll_map), len(missing), rows_missing))
        if missing:
            print("  missing=%s" % sorted(missing)[:20])
            print("  classify: invalid=%d gantry=%d loc_std=%d other=%d"
                  % (len(invalid), len(in_gantry), len(in_loc), len(other)))

    print("\n=== 3. 旧 API 门架 map / 流水 gantry 字段 ===")
    fee_gantry = vals("ods_lwzxsfsj_fee_records_01", "gantryid")
    miss = set(fee_gantry) - old_gantry_map
    print("fee.gantryid: rows=%d distinct=%d missing_distinct=%d rows_missing=%d missing=%s"
          % (len(fee_gantry), len(set(fee_gantry)), len(miss),
             sum(1 for x in fee_gantry if x not in old_gantry_map), sorted(miss)))
    fee_hex = vals("ods_lwzxsfsj_fee_records_01", "gantryhex")
    miss_hex = set(fee_hex) - gantry_hex
    print("fee.gantryhex: distinct=%d missing_distinct=%d rows_missing=%d missing=%s"
          % (len(set(fee_hex)), len(miss_hex),
             sum(1 for x in fee_hex if x not in gantry_hex), sorted(miss_hex)))
    fee_eh = set(vals("ods_lwzxsfsj_fee_records_01", "entollstationhex"))
    print("fee.entollstationhex: distinct=%d hit toll.hex_code=%d (ODS hex_code 仅 %d 个)"
          % (len(fee_eh), len(fee_eh & toll_hex), len(toll_hex)))

    print("\n=== 4. 旧 SQL 直连假设 ===")
    # ZdataTrailTracksMapper.xml:82-83 用 toll_code = entollstationid/extollstationid
    fit = rows["zdata_trail_fitting"]
    fi = idx["zdata_trail_fitting"]
    hit_any = 0
    for r in fit:
        en = norm(r[fi["entollstationid"]])
        ex = norm(r[fi["extollstationid"]])
        if (en and en in toll_code) or (ex and ex in toll_code):
            hit_any += 1
    print("zdata_trail_fitting 旧 SQL 用 toll_code 匹配 entollstationid/extollstationid: rows_hit=%d/%d"
          % (hit_any, len(fit)))
    # 新口径用 state_code_merge/toll map
    hit_any2 = 0
    for r in fit:
        en = norm(r[fi["entollstationid"]])
        ex = norm(r[fi["extollstationid"]])
        if (en and en in old_toll_map) or (ex and ex in old_toll_map):
            hit_any2 += 1
    print("同一批行用 toll_code ∪ state_code_merge 匹配: rows_hit=%d/%d" % (hit_any2, len(fit)))

    print("\n=== 5. 旧 changeData 的 locationMap(raw_code) + gantry/toll 前缀 map 解析轨迹点 ===")
    raw_to_std = {}
    for r in rows["zdata_location_dict"]:
        raw = norm(r[idx["zdata_location_dict"]["raw_code"]])
        std = norm(r[idx["zdata_location_dict"]["standard_code"]])
        if raw:
            raw_to_std[raw] = std
    loc_codes = collections.Counter()
    for r in rows["zdata_trail_fitting"]:
        tp = norm(r[idx["zdata_trail_fitting"]["trailpoints"]]) or ""
        for m in re.finditer(r'locationCode\\?"\s*:\s*\\?"([^"\\]*)', tp):
            loc_codes[m.group(1)] += 1
    stats = collections.Counter()
    missing_gantry = collections.Counter()
    for c, n in loc_codes.items():
        if ":" not in c:
            stats["no_prefix"] += n
            continue
        pre, val = c.split(":", 1)
        if pre in ("gantry", "gantryid", "bwlocation"):
            if val in old_gantry_map:
                stats["gantry_code_ok"] += n
            else:
                stats["gantry_code_missing_ods_or_name"] += n
                missing_gantry[(pre, val)] += n
        elif pre == "gantryip":
            std = raw_to_std.get(c)
            if std is None:
                stats["gantryip_missing_location_dict"] += n
            elif std in old_gantry_map:
                stats["gantryip_ok"] += n
            else:
                stats["gantryip_std_missing_ods"] += n
        elif pre == "stationip":
            std = raw_to_std.get(c)
            if std is None:
                stats["stationip_missing_location_dict"] += n
            elif std in old_toll_map:
                stats["stationip_ok"] += n
            else:
                stats["stationip_std_missing_ods"] += n
        elif pre == "serviceip":
            stats["serviceip_ok" if c in raw_to_std else "serviceip_missing_location_dict"] += n
        elif pre == "devip":
            stats["devip_to_service_ok" if ("serviceip:" + val) in raw_to_std else "devip_missing_location_dict"] += n
        else:
            stats["other:" + pre] += n
    print("trailpoints: distinct=%d total=%d" % (len(loc_codes), sum(loc_codes.values())))
    for k, v in stats.most_common():
        print("  %s=%d" % (k, v))
    print("  missing gantry/bwlocation details=%s" % dict(missing_gantry))

    print("\n=== 6. ODS 主键在 zdata_location_dict.standard_code 的覆盖 ===")
    for t, c in [
        ("ods_szdn_gantry", "gantry_code"), ("ods_szdn_toll", "toll_code"),
        ("ods_szdn_section", "section_code"), ("ods_szdn_service", "service_code"),
    ]:
        s = setv(t, c)
        print("%s: distinct=%d in_loc_std=%d missing=%d" % (t, len(s), len(s & loc_std), len(s - loc_std)))

    print("\n=== 7. snapshot / tracks 基础完整性 ===")
    for c, target, label in [
        ("gantrycode", gantry, "gantry_code"), ("hexcode", gantry_hex, "gantry_hex"),
        ("sectioncode", section_code, "section_code"), ("tollcode", toll_code, "toll_code"),
        ("orgcode", setv("ods_yhgl_v_base_org", "org_code"), "org_code"),
        ("roadcode", setv("ods_szdn_section", "road_code"), "section.road_code"),
    ]:
        v = vals("ods_rt_szdn_snapshot_flow_addcode", c)
        print("snapshot.%s: rows=%d distinct=%d missing=%d" % (c, len(v), len(set(v)), len(set(v) - target)))
    for c in ["enter_locationcode", "exit_locationcode"]:
        v = vals("zdata_trail_tracks", c)
        print("trail_tracks.%s: distinct=%d missing_raw=%d" % (c, len(set(v)), len(set(v) - old_location_map)))


if __name__ == "__main__":
    main()

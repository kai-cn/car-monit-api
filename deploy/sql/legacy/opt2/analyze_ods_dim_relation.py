#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
legacy jl_data01 基础表 / dim 维表 / OBU 关系分析脚本

用途：为《dim 维度表重构评估报告》提供可复现证据。只读 legacy dump，不写库。
用法：
  python3 analyze_legacy_dim.py /path/to/docs/jl_data01-26-11-30.sql
输出：stdout 文本（建议重定向到 evidence/legacy-analysis.txt）

分析项：
  1) ods 基础表行数、主键范围、主键是否纯数值（用于判断能否作为流水外键）
  2) legacy 收费流水 obusn/obumac/vehicleplate 三者关系（判断 OBU 能否外置为维度）
  3) ods_szdn_service 的 code 重复情况（判断能否作为服务区维度权威源）
"""
import re
import sys
import collections

PATH = sys.argv[1] if len(sys.argv) > 1 else "docs/jl_data01-26-11-30.sql"

TABLES = [
    "ods_szdn_gantry",
    "ods_szdn_toll",
    "ods_szdn_section",
    "ods_yhgl_v_base_org",
    "ods_szdn_gantry_ip",
    "ods_szdn_toll_station_ip",
    "ods_szdn_service",
]


def split_vals(body):
    """按顶层逗号切分 VALUES(...) 内容，正确处理单引号与 '' 转义。"""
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
    if v is None:
        return None
    v = v.strip()
    return None if v in ("NULL", "") else v


def analyze_ods_counts():
    print("=== 1. ods 基础表行数 / 主键 ===")
    rows = {t: [] for t in TABLES}
    pat = re.compile(r'INSERT INTO "jl_data01"\."(' + "|".join(TABLES) + r')" VALUES \((.*)\);')
    with open(PATH, encoding="utf-8", errors="ignore") as f:
        for line in f:
            m = pat.match(line)
            if not m:
                continue
            t, body = m.group(1), m.group(2)
            vals = split_vals(body)
            rows[t].append(vals[0].strip("'"))
    for t in TABLES:
        ids = rows[t]
        numeric = [int(x) for x in ids if x.lstrip("-").isdigit()]
        print(
            f"{t}: rows={len(ids)} numeric_pk={len(numeric)}/{len(ids)} "
            f"min={min(numeric) if numeric else None} max={max(numeric) if numeric else None}"
        )
    return rows


def analyze_service_codes():
    print("\n=== 3. ods_szdn_service code 重复情况 ===")
    # 列序：id, service_code, service_name, ...（按 dump 定义，service_code 为第 2 列左右）
    codes = collections.Counter()
    pat = re.compile(r'INSERT INTO "jl_data01"\."ods_szdn_service" VALUES \((.*)\);')
    with open(PATH, encoding="utf-8", errors="ignore") as f:
        for line in f:
            m = pat.match(line)
            if not m:
                continue
            vals = split_vals(m.group(1))
            # 找到第一个非 id 的短字符串列作为 code 兜底：优先第 2 列
            if len(vals) >= 2:
                codes[norm(vals[1].strip("'"))] += 1
    total = sum(codes.values())
    print(f"rows={total} distinct_code={len(codes)} max_rows_per_code={max(codes.values()) if codes else 0}")


def analyze_fee_obu():
    print("\n=== 2. legacy 收费流水 OBU / 车牌关系 ===")
    cols, in_tbl = [], False
    with open(PATH, encoding="utf-8", errors="ignore") as f:
        for line in f:
            if 'CREATE TABLE "jl_data01"."ods_lwzxsfsj_fee_records_01"' in line:
                in_tbl = True
                continue
            if in_tbl:
                s = line.strip()
                if s == ")" or s.startswith(");"):
                    break
                m = re.match(r'\s*"([^"]+)"\s+', line)
                if m:
                    cols.append(m.group(1))
    idx = {c: i for i, c in enumerate(cols)}
    need = ["obusn", "obumac", "vehicleplate", "obuvehicleplate"]
    missing = [c for c in need if c not in idx]
    if missing:
        print(f"列缺失，跳过: {missing}")
        return

    prefix = 'INSERT INTO "jl_data01"."ods_lwzxsfsj_fee_records_01" VALUES ('
    rows = []
    with open(PATH, encoding="utf-8", errors="ignore") as f:
        for line in f:
            if not line.startswith(prefix):
                continue
            body = line[len(prefix):].strip()
            if body.endswith(");"):
                body = body[:-2]
            vals = split_vals(body)
            if len(vals) == len(cols):
                rows.append(vals)

    def plate_of(v):
        v = norm(v)
        return v.split("_")[0] if v else None

    obu_plates = collections.defaultdict(set)
    plate_obus = collections.defaultdict(set)
    obu_macs = collections.defaultdict(set)
    obu_len = collections.Counter()
    mac_len = collections.Counter()
    nonnull = 0
    mismatch_obuvehicle = 0
    for r in rows:
        obu = norm(r[idx["obusn"]].strip("'"))
        mac = norm(r[idx["obumac"]].strip("'"))
        plate = plate_of(r[idx["vehicleplate"]].strip("'"))
        ovp = plate_of(r[idx["obuvehicleplate"]].strip("'"))
        if obu:
            nonnull += 1
            obu_len[len(obu)] += 1
            if plate:
                obu_plates[obu].add(plate)
                plate_obus[plate].add(obu)
            if mac:
                obu_macs[obu].add(mac)
        if mac:
            mac_len[len(mac)] += 1
        if plate and ovp and plate != ovp:
            mismatch_obuvehicle += 1

    multi_obu_plate = {p: sorted(o) for p, o in plate_obus.items() if len(o) > 1}
    multi_plate_obu = {o: sorted(p) for o, p in obu_plates.items() if len(p) > 1}
    multi_mac_obu = {o: sorted(m) for o, m in obu_macs.items() if len(m) > 1}

    print(f"fee rows={len(rows)} nonnull_obusn={nonnull}")
    print(f"distinct_obusn={len(obu_plates)} distinct_plate={len(plate_obus)}")
    print(f"obusn_len_dist={dict(obu_len)} obumac_len_dist={dict(mac_len)}")
    print(f"plate_with_multiple_obu={len(multi_obu_plate)}  examples={list(multi_obu_plate.items())[:5]}")
    print(f"obu_with_multiple_plate={len(multi_plate_obu)}  examples={list(multi_plate_obu.items())[:5]}")
    print(f"obu_with_multiple_mac={len(multi_mac_obu)}")
    print(f"vehicleplate!=obuvehicleplate={mismatch_obuvehicle}")


if __name__ == "__main__":
    print(f"input={PATH}")
    analyze_ods_counts()
    analyze_service_codes()
    analyze_fee_obu()

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
@description: 解析 docs/jl_data01-26-11-30.sql 基准 dump 与 opt2 DDL，产出 36 号评估文档
              （docs/flink/36-表结构迁移工作量评估与落地方案.md）引用的全部实测证据：
              表/列/行数、非空列、约束索引、字典来源、字典匹配率、数据质量/类型问题、轨迹点统计。
@author: Tencent Hunyuan Hy
@date: 2026-12-21 16:48:01
@usage: python analyze_baseline.py [--sql <dump.sql>] [--opt2-dir <opt2目录>] [--out-dir <输出目录>]
        默认从仓库根读取 docs/jl_data01-26-11-30.sql 与 car-monit-flink/deploy/sql/opt2，
        默认输出到本脚本所在目录（metrics.json + *.csv + analyze_baseline.out.txt）。
@dependencies: Python 3.8+（仅标准库：re/json/csv/argparse/pathlib/collections）；
               输入 docs/jl_data01-26-11-30.sql、car-monit-flink/deploy/sql/opt2/01-flow-tables.sql、
               02-trail-tables.sql（由 36 号评估文档生成日期的基准快照，脚本不修改输入文件）。
"""

import argparse
import collections
import csv
import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[4]
DEFAULT_SQL = REPO_ROOT / "docs" / "jl_data01-26-11-30.sql"
DEFAULT_OPT2_DIR = REPO_ROOT / "car-monit-flink" / "deploy" / "sql" / "opt2"

TARGET_TABLES = [
    "ods_rt_szdn_snapshot_flow_addcode",
    "ods_rt_szdn_snapshot_flow_provcapture_addcode",
    "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
    "ods_lwzxsfsj_fee_records_01",
    "ods_lwzxsfsj_fee_station_enter_01",
    "ods_lwzxsfsj_fee_station_exit_01",
    "ods_szdn_province_border_vehicle_weight_newstructure",
    "ods_cxzt_fwqclls",
    "zdata_trail_fitting",
    "search_sync_outbox",
]
ARCHIVE_TABLE = "ods_raw_event_archive"

DIM_SOURCES = {
    "ods_szdn_gantry": ["gantry_code", "hex_code", "pile_no", "road_code"],
    "ods_szdn_gantry_ip": ["ip"],
    "ods_szdn_section": ["section_code"],
    "ods_szdn_toll": ["toll_code", "hex_code", "state_code"],
    "ods_szdn_toll_station_ip": ["ip"],
    "ods_szdn_service": ["service_name", "service_code"],
    "ods_yhgl_v_base_org": ["org_code"],
    "zdata_location_dict": ["type", "standard_code", "raw_code"],
}


def parse_create_blocks(lines, qualified_prefix):
    """解析 CREATE TABLE 块，返回 {表名: [列名, ...]} 与 {表名: 块起始行号}。

    qualified_prefix 例如 '\"jl_data01\"\\.\"'（dump）或 '\"\"'（opt2 DDL）。
    """
    cols_by_table = {}
    start_lines = {}
    i = 0
    n = len(lines)
    while i < n:
        line = lines[i].rstrip("\r")
        m = None
        if qualified_prefix == "dump":
            m = re.match(r'^CREATE TABLE "jl_data01"\."([^"]+)" \($', line)
        else:
            m = re.match(r'^CREATE TABLE(?: IF NOT EXISTS)? "([^"]+)" \($', line)
        if not m:
            i += 1
            continue
        name = m.group(1)
        start_lines[name] = i + 1
        j = i + 1
        cols = []
        while j < n:
            l = lines[j].rstrip("\r")
            if l.strip() in (")", ");") or l.startswith(")"):
                break
            s = l.strip()
            if s and not s.startswith("CONSTRAINT") and not s.startswith("PRIMARY KEY") \
                    and not s.startswith("UNIQUE") and not s.startswith("--"):
                cm = re.match(r'^"?([A-Za-z_][A-Za-z0-9_]*)"?\s+', s)
                if cm:
                    cols.append(cm.group(1))
            j += 1
        cols_by_table[name] = cols
        i = j
    return cols_by_table, start_lines


def parse_values(line):
    """解析单行 INSERT ... VALUES (...) 中的值列表；仅处理单引号字符串，'' 还原为单引号。"""
    pos = line.find("VALUES (")
    if pos < 0:
        return None
    pos += len("VALUES (")
    vals = []
    cur = []
    in_str = False
    i = pos
    n = len(line)
    while i < n:
        ch = line[i]
        if in_str:
            if ch == "'":
                if i + 1 < n and line[i + 1] == "'":
                    cur.append("'")
                    i += 2
                    continue
                in_str = False
                i += 1
                continue
            cur.append(ch)
            i += 1
            continue
        if ch == "'":
            in_str = True
            i += 1
            continue
        if ch == ",":
            vals.append("".join(cur).strip())
            cur = []
            i += 1
            continue
        if ch == ")" and i + 1 < n and line[i + 1] == ";":
            vals.append("".join(cur).strip())
            return vals
        cur.append(ch)
        i += 1
    return vals


def is_null(v):
    return v is None or v.upper() == "NULL"


def unq(v):
    if is_null(v):
        return None
    if len(v) >= 2 and v[0] == "'" and v[-1] == "'":
        return v[1:-1]
    return v


NUM_RE = re.compile(r"-?\d+")
UUID_RE = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
HEX32_RE = re.compile(r"[0-9a-fA-F]{32}")
MONEY_RE = re.compile(r"-?\d+(\.\d{1,2})?")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sql", default=str(DEFAULT_SQL))
    ap.add_argument("--opt2-dir", default=str(DEFAULT_OPT2_DIR))
    ap.add_argument("--out-dir", default=str(Path(__file__).resolve().parent))
    args = ap.parse_args()

    sql_path = Path(args.sql)
    opt2_dir = Path(args.opt2_dir)
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    raw = sql_path.read_text(encoding="utf-8", errors="replace")
    lines = raw.split("\n")
    report = []

    def say(s=""):
        report.append(s)

    # ---------- 1. 结构/对象扫描 ----------
    cols_by_table, table_lines = parse_create_blocks(lines, "dump")
    all_table_names = sorted(cols_by_table)

    opt2_cols = {}
    for fn in ("01-flow-tables.sql", "02-trail-tables.sql"):
        p = opt2_dir / fn
        if p.exists():
            c, _ = parse_create_blocks(p.read_text(encoding="utf-8", errors="replace").split("\n"), "opt2")
            opt2_cols.update(c)

    alter_stmts = collections.defaultdict(list)
    for line in lines:
        m = re.match(r'^ALTER TABLE "jl_data01"\."([^"]+)"\s+(.*);\s*$', line)
        if m:
            alter_stmts[m.group(1)].append(m.group(2))

    indexes = collections.defaultdict(list)
    for i, line in enumerate(lines):
        # Navicat dump 的 CREATE INDEX 跨多行（USING btree ( ... ) WHERE ...;），
        # 这里只抓首行取索引名/表名/首行定义，语句总数以首行计数为准。
        m = re.match(r'^CREATE (UNIQUE )?INDEX "([^"]+)" ON "jl_data01"\."([^"]+)" (.*)$', line)
        if m:
            indexes[m.group(3)].append({
                "unique": bool(m.group(1)),
                "name": m.group(2),
                "definition": m.group(4).rstrip(),
            })

    sequences = [l for l in lines if l.startswith("CREATE SEQUENCE")]
    functions = [l for l in lines if re.match(r"^CREATE (OR REPLACE )?FUNCTION", l)]
    views = [l for l in lines if re.match(r"^CREATE (OR REPLACE )?VIEW", l)]
    partitioned_create = [l for l in lines if l.startswith("CREATE TABLE") and "PARTITION BY" in l.upper()]
    partition_by_mentions = sum(1 for l in lines if "PARTITION BY" in l.upper())

    # ---------- 2. 数据解析 ----------
    data = collections.defaultdict(list)
    data_bytes = collections.Counter()
    insert_lines = collections.Counter()
    total_insert_statements = 0
    for line in lines:
        m = re.match(r'^INSERT INTO "jl_data01"\."([^"]+)"', line)
        if not m:
            continue
        t = m.group(1)
        total_insert_statements += 1
        insert_lines[t] += 1
        data_bytes[t] += len(line.encode("utf-8"))
        vals = parse_values(line)
        if vals is not None:
            data[t].append(vals)

    def col_idx(t, col):
        return cols_by_table[t].index(col)

    def values(t, col):
        if t not in cols_by_table or col not in cols_by_table[t] or t not in data:
            return []
        ci = col_idx(t, col)
        out = []
        for r in data[t]:
            if ci < len(r) and not is_null(r[ci]):
                out.append(unq(r[ci]))
        return out

    # ---------- 3. 基线总览 ----------
    total_cols = sum(len(c) for c in cols_by_table.values())
    say("# jl_data01 基线解析报告（36 号评估证据）")
    say("SQL: %s (%d bytes)" % (sql_path, len(raw.encode("utf-8"))))
    say("tables=%d columns=%d insert_statements=%d parsed_rows=%d" % (
        len(cols_by_table), total_cols, total_insert_statements, sum(len(v) for v in data.values())))
    say("sequences=%d functions=%d views=%d create_index=%d alter_table_constraints=%d" % (
        len(sequences), len(functions), len(views), sum(len(v) for v in indexes.values()),
        sum(len(v) for v in alter_stmts.values())))
    say("partitioned_create_tables=%d partition_by_mentions=%d (均为 v3_* 函数文本，无实际分区表)" % (
        len(partitioned_create), partition_by_mentions))
    say("target_present=%d/%d missing=%s" % (
        sum(1 for t in TARGET_TABLES if t in cols_by_table), len(TARGET_TABLES),
        ARCHIVE_TABLE if ARCHIVE_TABLE not in cols_by_table else "-"))
    say("")

    # ---------- 4. 目标表统计 ----------
    target_stats = []
    say("## 目标表统计（基准 10 表 + 缺失 archive）")
    say("table,rows,data_mb,legacy_cols,opt2_cols,nonnull_cols,allnull_cols,constraints,indexes")
    for t in TARGET_TABLES + [ARCHIVE_TABLE]:
        present = t in cols_by_table
        rows = len(data.get(t, []))
        rc = len(cols_by_table.get(t, []))
        oc = len(opt2_cols.get(t, [])) if t in opt2_cols else 0
        ne = 0
        allnull = []
        if present:
            for ci, c in enumerate(cols_by_table[t]):
                cnt = sum(1 for r in data.get(t, []) if ci < len(r) and not is_null(r[ci]))
                if cnt > 0:
                    ne += 1
                else:
                    allnull.append(c)
        cons = alter_stmts.get(t, [])
        idx = indexes.get(t, [])
        mb = data_bytes.get(t, 0) / 1048576.0
        stat = {
            "table": t,
            "present_in_baseline": present,
            "rows": rows,
            "data_mb": round(mb, 4),
            "legacy_cols": rc,
            "opt2_cols": oc,
            "nonnull_cols": ne,
            "allnull_cols": len(allnull),
            "allnull_col_names": allnull,
            "constraints": cons,
            "indexes": idx,
        }
        target_stats.append(stat)
        say("%s,%d,%s,%s,%s,%s,%s,%d,%d" % (
            t, rows, ("%.4f" % mb), rc if present else "-", oc if oc else "-",
            ne if present else "-", len(allnull) if present else "-", len(cons), len(idx)))

    for st in target_stats:
        if st["present_in_baseline"]:
            say("  all-null[%s] (%d): %s" % (
                st["table"], st["allnull_cols"], ", ".join(st["allnull_col_names"])))
    say("  constraints:")
    for t in TARGET_TABLES + [ARCHIVE_TABLE]:
        if alter_stmts.get(t):
            for c in alter_stmts[t]:
                say("    %s :: %s" % (t, c))
        else:
            say("    %s :: (none)" % t)
    say("  indexes:")
    for t in sorted(indexes):
        for x in indexes[t]:
            say("    %s :: %s%s (%s)" % (t, "UNIQUE " if x["unique"] else "", x["name"], x["definition"]))
    say("")
    for l in sequences:
        say("  SEQ %s" % l[:140])
    for l in functions:
        say("  FUNC %s" % l[:180])
    say("")

    # ---------- 5. 字典来源盘点 ----------
    dim_stats = []
    say("## 字典来源统计")
    say("source_table,rows,%s" % ",".join("distinct_" + c for c in
        ["gantry_code", "hex_code", "pile_no", "road_code", "ip", "section_code",
         "toll_code", "state_code", "service_name", "service_code", "org_code",
         "type", "standard_code", "raw_code"]))
    for t, cols in DIM_SOURCES.items():
        rows = len(data.get(t, []))
        ds = {}
        for c in cols:
            if t in cols_by_table and c in cols_by_table[t]:
                ds[c] = len(set(values(t, c)))
            else:
                ds[c] = None
        dim_stats.append({
            "table": t, "rows": rows,
            "distinct": ds,
            "columns": {c: (len(cols_by_table[t]) if t in cols_by_table and c in cols_by_table[t] else None)
                        for c in cols},
        })
        say("%s,%d,%s" % (t, rows, ",".join(
            str(ds.get(c, "")) if ds.get(c) is not None else "" for c in
            ["gantry_code", "hex_code", "pile_no", "road_code", "ip", "section_code",
             "toll_code", "state_code", "service_name", "service_code", "org_code",
             "type", "standard_code", "raw_code"])))
    # location dict type distribution
    loc = {}
    if "zdata_location_dict" in data:
        ci = col_idx("zdata_location_dict", "type")
        loc = dict(collections.Counter(unq(r[ci]) for r in data["zdata_location_dict"] if ci < len(r) and not is_null(r[ci])))
    say("zdata_location_dict type distribution: %s" % json.dumps(loc, ensure_ascii=False))
    say("")

    # 字典码集合
    def code_set(t, col):
        return set(x for x in values(t, col) if x)

    gantry_codes = code_set("ods_szdn_gantry", "gantry_code")
    gantry_hexes = code_set("ods_szdn_gantry", "hex_code")
    gantry_piles = code_set("ods_szdn_gantry", "pile_no")
    gantry_roads = code_set("ods_szdn_gantry", "road_code")
    toll_codes = code_set("ods_szdn_toll", "toll_code")
    toll_hexes = code_set("ods_szdn_toll", "hex_code")
    toll_states = code_set("ods_szdn_toll", "state_code")
    section_codes = code_set("ods_szdn_section", "section_code")
    service_codes = code_set("ods_szdn_service", "service_code")
    org_codes = code_set("ods_yhgl_v_base_org", "org_code")
    gantry_ips = code_set("ods_szdn_gantry_ip", "ip")
    toll_ips = code_set("ods_szdn_toll_station_ip", "ip")
    loc_std = code_set("zdata_location_dict", "standard_code")
    loc_raw = code_set("zdata_location_dict", "raw_code")
    loc_all = loc_std | loc_raw

    gp14 = set(c[:14] for c in gantry_codes if len(c) >= 14)
    tp14 = set(c[:14] for c in toll_codes if len(c) >= 14)
    sp14 = set(c[:14] for c in service_codes if len(c) >= 14)
    prefix14 = gp14 | tp14 | sp14

    def ratio(ss, dims):
        vals = [x for x in ss if x is not None]
        n = sum(1 for x in vals if x in dims)
        return n, len(vals)

    def pre14(vals):
        vv = [x for x in vals if x is not None]
        return sum(1 for x in vv if x[:14] in prefix14), len(vv)

    match_rows = []

    def add_match(name, vals, dims):
        n, d = ratio(vals, dims)
        match_rows.append({"check": name, "matched": n, "total": d,
                           "ratio": round(100.0 * n / d, 2) if d else None})
        say("MATCH %s: %d/%d (%.0f%%)" % (name, n, d, 100.0 * n / d if d else 0))

    def add_pre14(name, vals):
        n, d = pre14(vals)
        match_rows.append({"check": name, "matched": n, "total": d,
                           "ratio": round(100.0 * n / d, 2) if d else None})
        say("MATCH %s: %d/%d (%.0f%%)" % (name, n, d, 100.0 * n / d if d else 0))

    say("## 字典匹配率（空值不计入分母，精确字符串比较）")
    add_match("addcode.gantrycode -> gantry.gantry_code", values("ods_rt_szdn_snapshot_flow_addcode", "gantrycode"), gantry_codes)
    add_match("addcode.hexcode -> gantry.hex_code", values("ods_rt_szdn_snapshot_flow_addcode", "hexcode"), gantry_hexes)
    add_match("addcode.pileno -> gantry.pile_no", values("ods_rt_szdn_snapshot_flow_addcode", "pileno"), gantry_piles)
    add_match("addcode.roadcode -> gantry.road_code", values("ods_rt_szdn_snapshot_flow_addcode", "roadcode"), gantry_roads)
    add_match("addcode.sectioncode -> section.section_code", values("ods_rt_szdn_snapshot_flow_addcode", "sectioncode"), section_codes)
    add_match("addcode.tollcode -> toll.toll_code", values("ods_rt_szdn_snapshot_flow_addcode", "tollcode"), toll_codes)
    add_match("addcode.orgcode -> org.org_code", values("ods_rt_szdn_snapshot_flow_addcode", "orgcode"), org_codes)
    add_match("addcode.deviceip -> gantry_ip.ip", values("ods_rt_szdn_snapshot_flow_addcode", "deviceip"), gantry_ips)
    add_match("station.tollcode -> toll.toll_code", values("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "tollcode"), toll_codes)
    add_match("station.orgcode -> org.org_code", values("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "orgcode"), org_codes)
    add_match("station.deviceip -> toll_station_ip.ip", values("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "deviceip"), toll_ips)
    add_match("station.tollcode -> zdata_location_dict", values("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "tollcode"), loc_all)
    add_match("fee.gantryid -> gantry.gantry_code", values("ods_lwzxsfsj_fee_records_01", "gantryid"), gantry_codes)
    add_match("fee.gantryid -> loc_std", values("ods_lwzxsfsj_fee_records_01", "gantryid"), loc_std)
    add_match("fee.entollstationhex -> toll.hex_code", values("ods_lwzxsfsj_fee_records_01", "entollstationhex"), toll_hexes)
    add_match("fee.entollstationhex -> loc_all", values("ods_lwzxsfsj_fee_records_01", "entollstationhex"), loc_all)
    add_match("enter.entollstationid -> gantry_code", values("ods_lwzxsfsj_fee_station_enter_01", "entollstationid"), gantry_codes)
    add_match("enter.entollstationid -> toll_code", values("ods_lwzxsfsj_fee_station_enter_01", "entollstationid"), toll_codes)
    add_match("enter.entollstationid -> loc_all", values("ods_lwzxsfsj_fee_station_enter_01", "entollstationid"), loc_all)
    add_pre14("enter.entollstationid prefix14", values("ods_lwzxsfsj_fee_station_enter_01", "entollstationid"))
    add_match("exit.entollstationid -> gantry_code", values("ods_lwzxsfsj_fee_station_exit_01", "entollstationid"), gantry_codes)
    add_match("exit.entollstationid -> loc_all", values("ods_lwzxsfsj_fee_station_exit_01", "entollstationid"), loc_all)
    add_pre14("exit.entollstationid prefix14", values("ods_lwzxsfsj_fee_station_exit_01", "entollstationid"))
    add_match("exit.extollstationid -> gantry_code", values("ods_lwzxsfsj_fee_station_exit_01", "extollstationid"), gantry_codes)
    add_match("exit.extollstationid -> loc_all", values("ods_lwzxsfsj_fee_station_exit_01", "extollstationid"), loc_all)
    add_pre14("exit.extollstationid prefix14", values("ods_lwzxsfsj_fee_station_exit_01", "extollstationid"))
    add_match("trail.entollstationid -> gantry_code", values("zdata_trail_fitting", "entollstationid"), gantry_codes)
    add_match("trail.entollstationid -> loc_std", values("zdata_trail_fitting", "entollstationid"), loc_std)
    add_match("trail.entollstationid -> loc_all", values("zdata_trail_fitting", "entollstationid"), loc_all)
    add_pre14("trail.entollstationid prefix14", values("zdata_trail_fitting", "entollstationid"))
    add_match("trail.extollstationid -> gantry_code", values("zdata_trail_fitting", "extollstationid"), gantry_codes)
    add_match("trail.extollstationid -> loc_all", values("zdata_trail_fitting", "extollstationid"), loc_all)
    add_pre14("trail.extollstationid prefix14", values("zdata_trail_fitting", "extollstationid"))
    add_match("trail.entolllaneid -> loc_raw", values("zdata_trail_fitting", "entolllaneid"), loc_raw)
    add_pre14("trail.entolllaneid prefix14", values("zdata_trail_fitting", "entolllaneid"))
    add_pre14("trail.extolllaneid prefix14", values("zdata_trail_fitting", "extolllaneid"))
    add_match("prov.gantryid -> gantry_code", values("ods_rt_szdn_snapshot_flow_provcapture_addcode", "gantryid"), gantry_codes)
    add_match("prov.gantryid -> loc_all", values("ods_rt_szdn_snapshot_flow_provcapture_addcode", "gantryid"), loc_all)
    add_match("weight.siteId -> loc_all", values("ods_szdn_province_border_vehicle_weight_newstructure", "siteId"), loc_all)
    say("")

    # ---------- 6. 数据质量/类型问题 ----------
    quality_rows = []

    def add_q(table, column, issue, bad, total, sample=None, extra=None):
        row = {"table": table, "column": column, "issue": issue, "bad": bad,
               "total": total, "sample": sample or "", "extra": extra or ""}
        quality_rows.append(row)
        say("FINDING %s.%s :: %s :: %d/%d :: sample=%s%s" % (
            table, column, issue, bad, total, str(sample)[:160],
            (" :: " + str(extra)) if extra else ""))

    def fmt_check(table, column, regex, issue, sample_n=4):
        vals = values(table, column)
        bad = [x for x in vals if not regex.fullmatch(x.strip())]
        add_q(table, column, issue, len(bad), len(vals), bad[:sample_n])
        return bad

    fmt_check("ods_rt_szdn_snapshot_flow_addcode", "big_id", NUM_RE, "non-numeric big_id")
    fmt_check("ods_lwzxsfsj_fee_records_01", "big_id", NUM_RE, "non-numeric big_id")
    fmt_check("ods_lwzxsfsj_fee_station_exit_01", "big_id", NUM_RE, "non-numeric big_id")
    fmt_check("ods_rt_szdn_snapshot_flow_provcapture_addcode", "guid", UUID_RE, "non-UUID guid")
    fmt_check("ods_rt_szdn_snapshot_flow_provcapture_addcode", "datauuid", UUID_RE, "non-UUID datauuid")
    fmt_check("ods_cxzt_fwqclls", "datauuid", UUID_RE, "non-UUID datauuid")
    fmt_check("zdata_trail_fitting", "cid", UUID_RE, "non-UUID cid")
    fmt_check("zdata_trail_fitting", "cid", HEX32_RE, "non-hex32 cid (complement of UUID check)")
    fmt_check("search_sync_outbox", "event_id", HEX32_RE, "non-hex32 event_id")
    fmt_check("ods_rt_szdn_snapshot_flow_addcode", "datauuid", UUID_RE, "non-UUID datauuid")
    fmt_check("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "datauuid", UUID_RE, "non-UUID datauuid")

    # guid suffix 32hex check
    gvals = values("ods_rt_szdn_snapshot_flow_provcapture_addcode", "guid")
    suffix_ok = sum(1 for g in gvals if "_" in g and HEX32_RE.fullmatch(g.split("_", 1)[1]))
    add_q("ods_rt_szdn_snapshot_flow_provcapture_addcode", "guid", "_ 后 32hex 可转 UUID", len(gvals) - suffix_ok, len(gvals), gvals[:2])
    add_q("search_sync_outbox", "event_id", "distinct event_id（与行数比较）",
          len(set(values("search_sync_outbox", "event_id"))), len(data.get("search_sync_outbox", [])),
          values("search_sync_outbox", "event_id")[:2])

    for table, col in [
        ("ods_lwzxsfsj_fee_records_01", "vehicleplate"),
        ("ods_lwzxsfsj_fee_station_exit_01", "exvehicleid"),
        ("ods_lwzxsfsj_fee_station_enter_01", "vehicleid"),
    ]:
        vals = values(table, col)
        with_suffix = [x for x in vals if "_" in x]
        add_q(table, col, "含 _颜色 后缀需拆分", len(with_suffix), len(vals), with_suffix[:3])

    for table in ("ods_lwzxsfsj_fee_station_enter_01", "ods_lwzxsfsj_fee_station_exit_01"):
        for col in ("terminalno", "terminaltransno"):
            fmt_check(table, col, NUM_RE, "non-numeric hex/terminal code (opt2 integer 不可直接转)")

    fmt_check("ods_lwzxsfsj_fee_records_01", "rateversion", NUM_RE, "non-numeric rateversion (opt2 smallint 不可转)")
    rv = values("ods_lwzxsfsj_fee_records_01", "rateversion")
    add_q("ods_lwzxsfsj_fee_records_01", "rateversion", "distinct 值", len(set(rv)), len(rv), list(dict.fromkeys(rv))[:4])

    wt = "ods_szdn_province_border_vehicle_weight_newstructure"
    for col in ("vehicleColorCode", "vehicleTypeCode", "dataType", "dataSource"):
        fmt_check(wt, col, NUM_RE, "non-numeric code (opt2 smallint 需枚举映射)")
    for col in ("plateColorCode", "plateTypeCode", "siteId"):
        fmt_check(wt, col, NUM_RE, "non-numeric code")

    # loadRate range（基准值允许 ".0744" 这类省略前导 0 的写法，直接 float 解析）
    lr = []
    lr_bad = []
    for x in values(wt, "loadRate"):
        try:
            lr.append(float(x))
        except ValueError:
            lr_bad.append(x)
    add_q(wt, "loadRate", "range min..max", len(lr_bad), len(lr) + len(lr_bad),
          [min(lr) if lr else None, max(lr) if lr else None],
          "x10000 max=%s" % (round(max(lr) * 10000) if lr else None))

    # axleArray
    axle_vals = values(wt, "axleArray")
    max_axles = 0
    max_axle_info = 0
    bad_axle = 0
    for a in axle_vals:
        try:
            j = json.loads(a)
            max_axles = max(max_axles, len(j))
            for e in j:
                max_axle_info = max(max_axle_info, int(e.get("axleInfo", 0)))
        except Exception:
            bad_axle += 1
    add_q(wt, "axleArray", "JSON parse bad", bad_axle, len(axle_vals), [],
          "max_axles=%d max_axleInfo=%d" % (max_axles, max_axle_info))

    # weight plateNo dirty markers
    pn = values(wt, "plateNo")
    dirty_pn = [x for x in pn if ("车牌" in x or "未匹配" in x)]
    add_q(wt, "plateNo", "脏值（车牌/未匹配）", len(dirty_pn), len(pn), list(dict.fromkeys(dirty_pn))[:4])

    # fee money maxima
    for col in ("fee", "payfee", "discountfee", "feemileage", "totalweight"):
        vals = values("ods_lwzxsfsj_fee_records_01", col)
        nums = [float(x) for x in vals if MONEY_RE.fullmatch(x.strip())]
        bad = [x for x in vals if not MONEY_RE.fullmatch(x.strip())]
        add_q("ods_lwzxsfsj_fee_records_01", col, "bad money format", len(bad), len(vals), bad[:3],
              "max=%s x100=%s" % (max(nums) if nums else None, round(max(nums) * 100) if nums else None))
    # exit feerate
    fe = [float(x) for x in values("ods_lwzxsfsj_fee_station_exit_01", "feerate") if x]
    add_q("ods_lwzxsfsj_fee_station_exit_01", "feerate", "range/x10000", 0, len(fe),
          [min(fe) if fe else None, max(fe) if fe else None],
          "x10000 max=%s" % (round(max(fe) * 10000) if fe else None))
    ef = values("ods_lwzxsfsj_fee_station_exit_01", "fee")
    add_q("ods_lwzxsfsj_fee_station_exit_01", "fee", "旧 int4 最大值（单位需确认）", 0, len(ef), [],
          "max=%s" % max(int(x) for x in ef))

    # outbox enums
    for col in ("status", "op", "table_name"):
        vals = values("search_sync_outbox", col)
        cnt = collections.Counter(vals)
        add_q("search_sync_outbox", col, "enum distribution", len(vals), len(vals),
              [], json.dumps(dict(cnt), ensure_ascii=False))

    # fee obu
    for col in ("obusn", "obumac"):
        vs = values("ods_lwzxsfsj_fee_records_01", col)
        add_q("ods_lwzxsfsj_fee_records_01", col, "distinct", len(set(vs)), len(vs), vs[:2])

    # cxzt all null except two
    if "ods_cxzt_fwqclls" in cols_by_table:
        nonnull_cols = []
        for ci, c in enumerate(cols_by_table["ods_cxzt_fwqclls"]):
            if any(ci < len(r) and not is_null(r[ci]) for r in data.get("ods_cxzt_fwqclls", [])):
                nonnull_cols.append(c)
        add_q("ods_cxzt_fwqclls", "*", "non-null columns in baseline", len(nonnull_cols),
              len(cols_by_table["ods_cxzt_fwqclls"]), nonnull_cols,
              "rows=%d datauuid=%s" % (len(data.get("ods_cxzt_fwqclls", [])),
                                       values("ods_cxzt_fwqclls", "datauuid")))

    # trailpoints stats
    tr = data.get("zdata_trail_fitting", [])
    tp_ci = col_idx("zdata_trail_fitting", "trailpoints")
    point_counts = []
    loc_ids = collections.Counter()
    loc_ref_total = 0
    loc_ref_matched = 0
    for r in tr:
        tp = unq(r[tp_ci]) if tp_ci < len(r) else ""
        n = tp.count("captureTime") if tp else 0
        point_counts.append(n)
        for m in re.finditer(r'locationId\\+":\\+"([^"\\]+)', tp or ""):
            loc_ids[m.group(1)] += 1
    all_codes = gantry_codes | toll_codes | service_codes | loc_all
    loc_ref_total = sum(loc_ids.values())
    loc_ref_matched = sum(c for k, c in loc_ids.items() if k in all_codes)
    unmatched_ids = [k for k in loc_ids if k not in all_codes]
    add_q("zdata_trail_fitting", "trailpoints", "points per row",
          sum(point_counts), len(point_counts),
          [], "avg=%.2f max=%d min=%d total_points=%d" % (
              (sum(point_counts) / len(point_counts)) if point_counts else 0,
              max(point_counts) if point_counts else 0,
              min(point_counts) if point_counts else 0,
              sum(point_counts)))
    add_q("zdata_trail_fitting", "trailpoints.locationId", "unmatched locationId refs",
          loc_ref_total - loc_ref_matched, loc_ref_total,
          unmatched_ids[:6], "distinct_locationIds=%d matched=%d" % (len(loc_ids), loc_ref_matched))
    say("")

    # ---------- 7. 输出 JSON / CSV / 文本 ----------
    metrics = {
        "source_sql": str(sql_path),
        "source_bytes": len(raw.encode("utf-8")),
        "generated_at": "2026-12-21 16:48:01",
        "overview": {
            "tables": len(cols_by_table),
            "columns": total_cols,
            "insert_statements": total_insert_statements,
            "parsed_rows": sum(len(v) for v in data.values()),
            "sequences": len(sequences),
            "functions": len(functions),
            "views": len(views),
            "create_index": sum(len(v) for v in indexes.values()),
            "alter_table_constraints": sum(len(v) for v in alter_stmts.values()),
            "partitioned_create_tables": len(partitioned_create),
            "partition_by_mentions": partition_by_mentions,
            "target_present": sum(1 for t in TARGET_TABLES if t in cols_by_table),
            "archive_present": ARCHIVE_TABLE in cols_by_table,
        },
        "target_tables": target_stats,
        "dict_sources": dim_stats,
        "location_dict_types": loc,
        "dictionary_match_rates": match_rows,
        "data_quality_findings": quality_rows,
        "table_names": all_table_names,
    }
    (out_dir / "metrics.json").write_text(
        json.dumps(metrics, ensure_ascii=False, indent=2), encoding="utf-8")

    with (out_dir / "target-table-stats.csv").open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f)
        w.writerow(["table", "present_in_baseline", "rows", "data_mb", "legacy_cols",
                    "opt2_cols", "nonnull_cols", "allnull_cols", "constraints", "indexes"])
        for st in target_stats:
            w.writerow([st["table"], st["present_in_baseline"], st["rows"], st["data_mb"],
                        st["legacy_cols"], st["opt2_cols"], st["nonnull_cols"],
                        st["allnull_cols"], len(st["constraints"]), len(st["indexes"])])

    with (out_dir / "dictionary-match-rates.csv").open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f)
        w.writerow(["check", "matched", "total", "ratio_percent"])
        for row in match_rows:
            w.writerow([row["check"], row["matched"], row["total"], row["ratio"]])

    with (out_dir / "data-quality-findings.csv").open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f)
        w.writerow(["table", "column", "issue", "bad", "total", "sample", "extra"])
        for row in quality_rows:
            w.writerow([row["table"], row["column"], row["issue"], row["bad"],
                        row["total"], row["sample"], row["extra"]])

    with (out_dir / "dictionary-source-stats.csv").open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f)
        w.writerow(["source_table", "rows"] + sorted({k for d in dim_stats for k in d["distinct"]}))
        keys = sorted({k for d in dim_stats for k in d["distinct"]})
        for d in dim_stats:
            w.writerow([d["table"], d["rows"]] + [d["distinct"].get(k, "") for k in keys])

    out_txt = out_dir / "analyze_baseline.out.txt"
    out_txt.write_text("\n".join(report) + "\n", encoding="utf-8")
    print("\n".join(report))
    print("\nWROTE: %s" % out_txt)
    print("WROTE: %s" % (out_dir / "metrics.json"))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""实测：解读《车辆轨迹数据说明文档.docx》与《车辆轨迹数据说明文档2.txt》中的
legacy 标识设计：v1 zdata_trail_tracks(uuid) / v2 zdata_trail_fitting(cid) /
流水表 cid、datauuid、guid / trail_points[].pointUuid。

命令：python3 scripts/12_legacy_identity_probe.py
输出：results/legacy_identity_probe.json / .md
"""
import json, os, re, collections, subprocess

DSN = "postgresql://postgres:pg-test-2026@127.0.0.1:5433/traffic"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UUID36 = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
HEX32 = re.compile(r"^[0-9a-f]{32}$")
NUM = re.compile(r"^[0-9]+$")


def q(sql):
    out = subprocess.check_output(["psql", DSN, "-At", "-F", "\x1f", "-R", "\x1e", "-c", sql], text=True)
    return [rec.split("\x1f") for rec in out.strip("\n\x1e").split("\x1e")]


def fmt(u):
    if u is None:
        return "NULL"
    if HEX32.match(u):
        return "32hex"
    if UUID36.match(u):
        return "uuid36"
    if NUM.match(u):
        return "numeric"
    return "other"


def analyze_trails(table, col, is_json_text):
    sel = col if is_json_text else f"array_to_string({col}, E'\\x02')"
    rows = q(f"SELECT {sel} FROM jl_data01.{table}")
    pts = []
    for (s,) in rows:
        if not s or s == "":
            continue
        if is_json_text:
            pts.extend(json.loads(s))
        else:
            for elem in s.split("\x02"):
                if elem and elem != "NULL":
                    pts.append(json.loads(elem))
    by_state = collections.defaultdict(lambda: {"points": 0, "fmt": collections.Counter(), "uuids": set()})
    for p in pts:
        st = p.get("stateType", "NULL")
        pu = p.get("pointUuid")
        b = by_state[st]
        b["points"] += 1
        b["fmt"][fmt(pu)] += 1
        if pu:
            b["uuids"].add(pu)
    return {
        "rows": len(rows),
        "points": len(pts),
        "distinct_point_uuid": len({p.get("pointUuid") for p in pts if p.get("pointUuid")}),
        "by_state": {k: {"points": v["points"], "distinct": len(v["uuids"]),
                         "formats": dict(v["fmt"])} for k, v in sorted(by_state.items())},
        "keys": sorted({k for p in pts for k in p.keys()}),
    }


def key_stats(table, col):
    rows = q(f"SELECT {col} FROM jl_data01.{table} WHERE {col} IS NOT NULL")
    vals = [r[0] for r in rows]
    return {
        "rows_total": int(q(f"SELECT count(*) FROM jl_data01.{table}")[0][0]),
        "nonnull": len(vals),
        "distinct": len(set(vals)),
        "formats": dict(collections.Counter(fmt(v) for v in vals)),
        "samples": vals[:3],
    }


def main():
    d = {}
    d["v1_tracks"] = {
        "rows": int(q("SELECT count(*) FROM jl_data01.zdata_trail_tracks")[0][0]),
        "distinct_uuid": int(q("SELECT count(distinct uuid) FROM jl_data01.zdata_trail_tracks")[0][0]),
        "type_dist": q("SELECT type, count(*) FROM jl_data01.zdata_trail_tracks GROUP BY 1 ORDER BY 1"),
        "uuid_format": dict(collections.Counter(fmt(r[0]) for r in q("SELECT uuid FROM jl_data01.zdata_trail_tracks"))),
        "multi_version_uuid": int(q("SELECT count(*) FROM (SELECT uuid FROM jl_data01.zdata_trail_tracks GROUP BY 1 HAVING count(*)>1) s")[0][0]),
        "max_versions_per_uuid": q("SELECT max(c) FROM (SELECT count(*) c FROM jl_data01.zdata_trail_tracks GROUP BY uuid) s")[0][0],
        "points": analyze_trails("zdata_trail_tracks", "trail_points", True),
    }
    d["v2_fitting"] = {
        "rows": int(q("SELECT count(*) FROM jl_data01.zdata_trail_fitting_legacy")[0][0]),
        "distinct_cid": int(q("SELECT count(distinct cid) FROM jl_data01.zdata_trail_fitting_legacy")[0][0]),
        "cid_format": dict(collections.Counter(fmt(r[0]) for r in q("SELECT cid FROM jl_data01.zdata_trail_fitting_legacy"))),
        "trailtype_dist": q("SELECT trailtype, count(*) FROM jl_data01.zdata_trail_fitting_legacy GROUP BY 1 ORDER BY 1"),
        "points": analyze_trails("zdata_trail_fitting_legacy", "trailpoints", False),
    }
    d["keys"] = {
        "fee_records_01.cid": key_stats("ods_lwzxsfsj_fee_records_01_legacy", "cid"),
        "fee_station_enter_01.cid": key_stats("ods_lwzxsfsj_fee_station_enter_01_legacy", "cid"),
        "fee_station_exit_01.cid": key_stats("ods_lwzxsfsj_fee_station_exit_01_legacy", "cid"),
        "gantry.datauuid": key_stats("ods_rt_szdn_snapshot_flow_addcode_legacy", "datauuid"),
        "prov.datauuid": key_stats("ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy", "datauuid"),
        "prov.guid": key_stats("ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy", "guid"),
        "station.datauuid": key_stats("ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy", "datauuid"),
        "weight.datauuid": key_stats("ods_szdn_province_border_vehicle_weight_newstructure_legacy", "datauuid"),
        "service_area.datauuid": key_stats("ods_cxzt_fwqclls_legacy", "datauuid"),
    }
    # 版本链样例
    d["v1_version_sample"] = q("""
        SELECT point_count, type, enter_time, exit_time, create_time
        FROM jl_data01.zdata_trail_tracks
        WHERE uuid='d5a0ca3f-b24a-4366-a19a-a3cc6de43858'
        ORDER BY point_count LIMIT 5""")

    # pointUuid 命中流水表键的实测（按 stateType 对应键）
    ksets = {
        "fee_records_01.cid": set(r[0] for r in q("SELECT cid FROM jl_data01.ods_lwzxsfsj_fee_records_01_legacy WHERE cid IS NOT NULL")),
        "fee_station_enter_01.cid": set(r[0] for r in q("SELECT cid FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01_legacy WHERE cid IS NOT NULL")),
        "fee_station_exit_01.cid": set(r[0] for r in q("SELECT cid FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_legacy WHERE cid IS NOT NULL")),
        "gantry.datauuid": set(r[0] for r in q("SELECT datauuid FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy WHERE datauuid IS NOT NULL")),
        "prov.datauuid": set(r[0] for r in q("SELECT datauuid FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy WHERE datauuid IS NOT NULL")),
        "prov.guid": set(r[0] for r in q("SELECT guid FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy WHERE guid IS NOT NULL")),
        "station.datauuid": set(r[0] for r in q("SELECT datauuid FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy WHERE datauuid IS NOT NULL")),
        "weight.datauuid": set(r[0] for r in q("SELECT datauuid FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy WHERE datauuid IS NOT NULL")),
        "service_area.datauuid": set(r[0] for r in q("SELECT datauuid FROM jl_data01.ods_cxzt_fwqclls_legacy WHERE datauuid IS NOT NULL")),
    }
    state_to_key = {
        "FeeRecord": "fee_records_01.cid", "FeeStationEnter": "fee_station_enter_01.cid",
        "FeeStationExit": "fee_station_exit_01.cid", "GantryCapture": "gantry.datauuid",
        "ProvCapture": "prov.datauuid", "StationCapture": "station.datauuid",
        "BorderWeighingCapture": "weight.datauuid", "BorderWeighing": "weight.datauuid",
        "ServiceAreaCapture": "service_area.datauuid", "ServiceArea": "service_area.datauuid",
    }
    d["point_uuid_key_hits"] = {}
    for label, table, col, is_text in [("v1", "zdata_trail_tracks", "trail_points", True),
                                        ("v2", "zdata_trail_fitting_legacy", "trailpoints", False)]:
        sel = col if is_text else f"array_to_string({col}, E'\\x02')"
        pts = []
        for (s,) in q(f"SELECT {sel} FROM jl_data01.{table}"):
            if not s: continue
            for p in (json.loads(s) if is_text else [json.loads(e) for e in s.split("\x02") if e and e != "NULL"]):
                pts.append(p)
        hits = collections.defaultdict(lambda: {"points": 0, "nonnull": 0, "hit": 0, "guid_hit": 0})
        for p in pts:
            st = p.get("stateType", "").split(":")[-1]
            key = state_to_key.get(st)
            if key is None: continue
            h = hits[key]
            h["points"] += 1
            pu = p.get("pointUuid")
            if pu:
                h["nonnull"] += 1
                if pu in ksets[key]: h["hit"] += 1
                if key == "prov.datauuid" and pu in ksets["prov.guid"]: h["guid_hit"] += 1
        d["point_uuid_key_hits"][label] = dict(hits)

    os.makedirs(os.path.join(ROOT, "results"), exist_ok=True)
    with open(os.path.join(ROOT, "results/legacy_identity_probe.json"), "w", encoding="utf-8") as f:
        json.dump(d, f, ensure_ascii=False, indent=2)
    lines = ["# legacy 标识设计实测（文档解读证据）", "", "```sql", "-- 版本 uuid 与点数", 
             "SELECT point_count, type, enter_time, exit_time, create_time FROM jl_data01.zdata_trail_tracks",
             "WHERE uuid='d5a0ca3f-b24a-4366-a19a-a3cc6de43858' ORDER BY point_count LIMIT 5;", "```", "",
             "## 第一版 zdata_trail_tracks",
             f"- 行数 {d['v1_tracks']['rows']} / distinct uuid {d['v1_tracks']['distinct_uuid']}，"
             f"多版本 uuid {d['v1_tracks']['multi_version_uuid']} 个，单 uuid 最多 {d['v1_tracks']['max_versions_per_uuid']} 个版本。",
             f"- uuid 格式 {d['v1_tracks']['uuid_format']}，type 分布 {d['v1_tracks']['type_dist']}。",
             f"- trail_points 点数 {d['v1_tracks']['points']['points']}，"
             f"distinct pointUuid {d['v1_tracks']['points']['distinct_point_uuid']}；点字段 {d['v1_tracks']['points']['keys']}。",
             "", "| stateType | 点数 | distinct pointUuid | 格式 |", "|---|---:|---:|---|"]
    for k, v in d["v1_tracks"]["points"]["by_state"].items():
        lines.append(f"| {k} | {v['points']} | {v['distinct']} | {v['formats']} |")
    lines += ["", "## 第二版 zdata_trail_fitting_legacy",
              f"- 行数 {d['v2_fitting']['rows']} / distinct cid {d['v2_fitting']['distinct_cid']}，"
              f"cid 格式 {d['v2_fitting']['cid_format']}，trailtype {d['v2_fitting']['trailtype_dist']}。",
              f"- trailpoints 点数 {d['v2_fitting']['points']['points']}，"
              f"distinct pointUuid {d['v2_fitting']['points']['distinct_point_uuid']}；点字段 {d['v2_fitting']['points']['keys']}。",
              "", "| stateType | 点数 | distinct pointUuid | 格式 |", "|---|---:|---:|---|"]
    for k, v in d["v2_fitting"]["points"]["by_state"].items():
        lines.append(f"| {k} | {v['points']} | {v['distinct']} | {v['formats']} |")
    lines += ["", "## 流水表标识列", "| 表.列 | 总行数 | 非空 | distinct | 格式 | 样例 |", "|---|---:|---:|---:|---|---|"]
    for k, v in d["keys"].items():
        lines.append(f"| {k} | {v['rows_total']} | {v['nonnull']} | {v['distinct']} | {v['formats']} | {', '.join(v['samples'])} |")
    lines += ["", "## pointUuid 命中对应流水表键（按 stateType）",
              "| 版本 | 流水表键 | 点数 | pointUuid 非空 | 命中 | 命中率(非空口径) |", "|---|---|---:|---:|---:|---:|"]
    for ver, mp in d["point_uuid_key_hits"].items():
        for k, v in mp.items():
            rate = f"{100.0 * v['hit'] / v['nonnull']:.1f}%" if v["nonnull"] else "-"
            lines.append(f"| {ver} | {k} | {v['points']} | {v['nonnull']} | {v['hit']} | {rate} |")
    with open(os.path.join(ROOT, "results/legacy_identity_probe.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    main()

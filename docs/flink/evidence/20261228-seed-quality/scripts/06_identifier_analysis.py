#!/usr/bin/env python3
"""
轨迹标识（cid / datauuid / guid / pointUuid）现状实测。

测量项：
  1. 轨迹点解码（codec v2 二进制 / legacy JSON 数组），统计点数、pointUuid 唯一性、state 分布；
  2. 轨迹 cid 与流水 cid 的可关联性（交集）；
  3. 轨迹 cid 是否等于契约定义的 md5(plate|firstPointUuid)；
  4. pointUuid 与各来源表业务键（datauuid/guid/big_id/cid）的匹配率；
  5. 同 cid 多行 / 版本字段检查。

输出：results/identifier_analysis.json、results/identifier_analysis.md
"""
import base64
import hashlib
import json
import os
import struct
import subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DSN = "postgresql://postgres:pg-test-2026@127.0.0.1:5433/traffic"
STATE_NAMES = ["FeeRecord", "GantryCapture", "StationCapture", "ProvCapture",
               "BorderWeighing", "ServiceAreaCapture"]


def psql(sql):
    out = subprocess.run(["psql", DSN, "-At", "-F", "\t", "-c", sql],
                         capture_output=True, text=True, check=True)
    return [line.split("\t") for line in out.stdout.strip().splitlines() if line]


def read_uvarint(buf, pos):
    shift = 0
    val = 0
    while True:
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if b < 0x80:
            return val, pos
        shift += 7


def unzigzag(v):
    return (v >> 1) ^ -(v & 1)


def decode_v2(blob):
    assert blob[0] == 2, f"unexpected codec version {blob[0]}"
    n = blob[1]
    pos = 2
    points = []
    prev_t = None
    prev_lon = 0
    prev_lat = 0
    for _ in range(n):
        v, pos = read_uvarint(blob, pos)
        dt = unzigzag(v)
        t = dt if prev_t is None else prev_t + dt
        uuid16 = blob[pos:pos + 16]
        pos += 16
        loc, pos = read_uvarint(blob, pos)
        v, pos = read_uvarint(blob, pos)
        dlon = unzigzag(v)
        v, pos = read_uvarint(blob, pos)
        dlat = unzigzag(v)
        lon = dlon if prev_t is None else prev_lon + dlon
        lat = dlat if prev_t is None else prev_lat + dlat
        speed = blob[pos]
        packed = blob[pos + 1]
        pos += 2
        state = (packed & 3) | (((packed >> 4) & 1) << 2)
        points.append({
            "t": t, "uuid": uuid16.hex(), "loc": loc, "lon": lon, "lat": lat,
            "speed": None if speed == 255 else speed, "state": state,
            "stateName": STATE_NAMES[state] if state < len(STATE_NAMES) else str(state),
            "direction": (packed >> 2) & 3,
        })
        prev_t, prev_lon, prev_lat = t, lon, lat
    return points


def norm_uuid(s):
    return (s or "").replace("-", "").lower()


def load_seed_trails():
    rows = psql("SELECT encode(cid,'hex'), plate, replace(encode(trailpoints_bin,'base64'), E'\\n', ''), point_count "
                "FROM jl_seedcheck.zdata_trail_fitting")
    trails = []
    for cid, plate, b64, pc in rows:
        pts = decode_v2(base64.b64decode(b64))
        trails.append({"cid": cid, "plate": plate, "points": pts, "point_count": int(pc)})
    return trails


def load_legacy_trails():
    rows = psql("SELECT cid, trailpoints FROM jl_data01.zdata_trail_fitting_legacy")
    trails = []
    for cid, arr in rows:
        # text[] 输出形如 {json1,json2}，用 json 解析数组元素里的 json 串较繁琐，
        # 改为逐行单独查询（见 load_legacy_trails_via_unnest）
        pass
    rows = psql("SELECT t.cid, p.point FROM jl_data01.zdata_trail_fitting_legacy t, "
                "unnest(t.trailpoints) AS p(point)")
    by_cid = {}
    for cid, js in rows:
        o = json.loads(js)
        by_cid.setdefault(cid, []).append({
            "uuid": norm_uuid(o.get("pointUuid")),
            "rawUuid": o.get("pointUuid"),
            "stateName": (o.get("stateType") or "").split(":")[-1],
        })
    for cid, pts in by_cid.items():
        trails.append({"cid": cid, "points": pts})
    return trails


def keys_of(sql):
    return {r[0] for r in psql(sql) if r and r[0] is not None}


def analyze(name, trails, keys):
    all_pts = [p for t in trails for p in t["points"]]
    uuids = [p["uuid"] for p in all_pts]
    state_counts = {}
    for p in all_pts:
        state_counts[p["stateName"]] = state_counts.get(p["stateName"], 0) + 1
    cid_contract_match = 0
    cid_checked = 0
    for t in trails:
        if not t["points"]:
            continue
        first = t["points"][0]["uuid"]
        calc = hashlib.md5((t.get("plate", "") + "|" + first).encode()).hexdigest() if "plate" in t else None
        if calc:
            cid_checked += 1
            if calc == t["cid"]:
                cid_contract_match += 1
    # pointUuid 与各来源键匹配
    match = {}
    for kname, kset in keys.items():
        if not kset:
            match[kname] = None
            continue
        hit = sum(1 for u in uuids if u in kset)
        match[kname] = {"hits": hit, "total": len(uuids),
                        "rate": round(hit / len(uuids), 4) if uuids else None}
    # 按 state 分组匹配 fee/gantry/prov/station
    by_state = {}
    for p in all_pts:
        by_state.setdefault(p["stateName"], []).append(p["uuid"])
    state_match = {}
    for st, us in by_state.items():
        entry = {"points": len(us), "distinct": len(set(us))}
        for kname in ("fee_cid", "fee_bigid", "gantry_datauuid", "prov_guid",
                      "station_datauuid", "weight_datauuid", "service_datauuid"):
            ks = keys.get(kname)
            if ks:
                entry["match_" + kname] = sum(1 for u in us if u in ks)
        state_match[st] = entry
    # 同 cid 多行
    cid_rows = {}
    for t in trails:
        cid_rows[t["cid"]] = cid_rows.get(t["cid"], 0) + 1
    return {
        "trail_rows": len(trails),
        "point_total": len(all_pts),
        "point_uuid_distinct": len(set(uuids)),
        "point_uuid_dup": len(uuids) - len(set(uuids)),
        "state_distribution": state_counts,
        "cid_distinct": len(cid_rows),
        "cid_multi_row": sum(1 for v in cid_rows.values() if v > 1),
        "cid_contract_md5_match": {"checked": cid_checked, "matched": cid_contract_match},
        "point_uuid_format": {
            "len32hex": sum(1 for u in uuids if len(u) == 32),
            "len36uuid": sum(1 for u in uuids if len(u) == 32 and False) or sum(
                1 for p in all_pts if "-" in (p.get("rawUuid") or "")),
            "len32_from_uuid": sum(1 for p in all_pts if len(p["uuid"]) == 32),
        },
        "point_uuid_match": match,
        "state_match": state_match,
    }


def main():
    seed_trails = load_seed_trails()
    legacy_trails = load_legacy_trails()
    # 补上 legacy 的 uuid 字符串（32hex / 36uuid 原始形态）
    for t in legacy_trails:
        for p in t["points"]:
            p["uuid"] = norm_uuid(p["uuid"])

    seed_keys = {
        "fee_cid": keys_of("SELECT cid FROM jl_seedcheck.ods_lwzxsfsj_fee_records_01 WHERE cid IS NOT NULL"),
        "fee_bigid": keys_of("SELECT big_id::text FROM jl_seedcheck.ods_lwzxsfsj_fee_records_01"),
        "gantry_datauuid": keys_of("SELECT replace(datauuid::text,'-','') FROM jl_seedcheck.ods_rt_szdn_snapshot_flow_addcode"),
        "prov_guid": keys_of("SELECT replace(guid::text,'-','') FROM jl_seedcheck.ods_rt_szdn_snapshot_flow_provcapture_addcode"),
        "station_datauuid": keys_of("SELECT replace(datauuid::text,'-','') FROM jl_seedcheck.ods_rt_szdn_snapshot_flow_stationcapture_addcode"),
        "weight_datauuid": keys_of("SELECT replace(datauuid::text,'-','') FROM jl_seedcheck.ods_szdn_province_border_vehicle_weight_newstructure"),
        "service_datauuid": keys_of("SELECT replace(datauuid::text,'-','') FROM jl_seedcheck.ods_cxzt_fwqclls"),
    }
    legacy_keys = {
        "fee_cid": keys_of("SELECT cid FROM jl_data01.ods_lwzxsfsj_fee_records_01_legacy WHERE cid IS NOT NULL"),
        "fee_bigid": keys_of("SELECT big_id FROM jl_data01.ods_lwzxsfsj_fee_records_01_legacy"),
        "gantry_datauuid": keys_of("SELECT replace(datauuid,'-','') FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_legacy"),
        "prov_guid": keys_of("SELECT replace(guid,'-','') FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy"),
        "station_datauuid": keys_of("SELECT replace(datauuid,'-','') FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy"),
        "weight_datauuid": keys_of("SELECT replace(datauuid,'-','') FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_legacy"),
        "service_datauuid": keys_of("SELECT replace(datauuid,'-','') FROM jl_data01.ods_cxzt_fwqclls_legacy"),
    }

    # 轨迹 cid 与流水 cid 的交集
    seed_trail_cids = {t["cid"] for t in seed_trails}
    legacy_trail_cids = {norm_uuid(t["cid"]) for t in legacy_trails}
    result = {
        "seed": analyze("seed", seed_trails, seed_keys),
        "legacy": analyze("legacy", legacy_trails, legacy_keys),
        "cid_join": {
            "seed_trail_cid_vs_fee_cid": len(seed_trail_cids & seed_keys["fee_cid"]),
            "legacy_trail_cid_vs_fee_cid": len(legacy_trail_cids & legacy_keys["fee_cid"]),
            "seed_trail_cids": len(seed_trail_cids),
            "legacy_trail_cids": len(legacy_trail_cids),
        },
        "legacy_cid_format": {
            "len32": sum(1 for c in legacy_trail_cids if len(c) == 32),
            "len36": sum(1 for c in legacy_trail_cids if len(c) == 36),
        },
    }
    with open(os.path.join(ROOT, "results/identifier_analysis.json"), "w", encoding="utf-8") as f:
        json.dump(result, f, ensure_ascii=False, indent=2)
    print(json.dumps(result, ensure_ascii=False, indent=2)[:4000])


if __name__ == "__main__":
    main()

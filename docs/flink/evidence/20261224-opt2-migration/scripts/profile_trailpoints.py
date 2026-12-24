#!/usr/bin/env python3
"""分析 zdata_trail_fitting.trailpoints JSON 结构与 locationId 映射情况。"""
import collections
import json
import os
import re

import psycopg

CONN = dict(host="127.0.0.1", port=5433, user="postgres", password="pg-test-2026",
            dbname="traffic", client_encoding="UTF8")

KEYS = collections.Counter()
STATE_TYPES = collections.Counter()
LOC_IDS = collections.Counter()
PTS = 0
MISSING_LONLAT = 0
BAD_UUID = 0
BAD_TIME = 0
LEN_CT = collections.Counter()
PER_ROW = []

with psycopg.connect(**CONN) as conn, conn.cursor() as cur:
    cur.execute("select id, standard_code, name, longitude, latitude from jl_data01.zdata_location_dict")
    loc_by_std = {}
    loc_by_raw = {}
    for i, std, name, lon, lat in cur.fetchall():
        if std:
            loc_by_std[std] = (i, name, lon, lat)
        loc_by_raw[str(i)] = (i, name, lon, lat)
    cur.execute("select cid, trailpoints from jl_data01.zdata_trail_fitting")
    rows = cur.fetchall()

for cid, arr in rows:
    PER_ROW.append(len(arr or []))
    for el in arr or []:
        PTS += 1
        try:
            p = json.loads(el)
        except Exception:
            print("BAD JSON", cid, el[:120])
            continue
        for k in p:
            KEYS[k] += 1
        STATE_TYPES[p.get("stateType")] += 1
        locid = p.get("locationId")
        if locid is None:
            locid = p.get("locationCode")
        LOC_IDS[locid] += 1
        if "lon" not in p or "lat" not in p:
            MISSING_LONLAT += 1
        if "pointUuid" in p:
            LEN_CT[len(str(p["pointUuid"]))] += 1
            if not re.fullmatch(r"[0-9a-fA-F]{32}|[0-9a-fA-F-]{36}", str(p["pointUuid"])):
                BAD_UUID += 1

unmatched = {k: v for k, v in LOC_IDS.items() if k not in loc_by_std}
print("rows", len(rows), "points", PTS, "min/max/avg", min(PER_ROW), max(PER_ROW), round(PTS / len(rows), 2))
print("keys", KEYS)
print("stateTypes", STATE_TYPES)
print("loc distinct", len(LOC_IDS), "unmatched refs", sum(unmatched.values()), "unmatched keys", len(unmatched))
print("unmatched top", sorted(unmatched.items(), key=lambda x: -x[1])[:15])
print("missing lonlat", MISSING_LONLAT, "bad uuid", BAD_UUID, "uuid lens", LEN_CT)

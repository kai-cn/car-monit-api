#!/usr/bin/env python3
"""opt2 迁移落地编排脚本（雪花 big_id 主键 + opt2 表结构）。

执行顺序：
  1) psql 执行 001_shadow_ddl.sql（重建影子表/字典表/元数据表）
  2) psql 执行 002_dict_seed.sql（字典种子 + 枚举码表）
  3) 雪花 ID 分配：按事件时间排序，worker_id=0，同毫秒序列自增（4096 溢出逻辑时间 +1ms），
     写入 opt2_id_alloc / opt2_id_map
  4) psql 执行 003_transform_ods.sql（8 张 ODS/Outbox 表 SQL 变换）
  5) Python 变换 weight（axleArray→axle_weights_bin）与 trail（trailpoints JSON→codec v2）
  6) 写 opt2_migration_progress

用法（WSL）：
  python3 migrate_opt2.py [--skip-ddl] [--skip-dict] [--only weight,trail]
环境变量：PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDATABASE（默认 127.0.0.1:5433 postgres/pg-test-2026/traffic）
"""
import argparse
import json
import os
import re
import struct
import subprocess
import sys
from datetime import datetime, timedelta, timezone

import psycopg

HERE = os.path.dirname(os.path.abspath(__file__))
SQL_DIR = HERE

EPOCH_MS = 1704067200000  # 2024-01-01T00:00:00Z
SH_TZ = timezone(timedelta(hours=8))  # legacy timestamp without time zone 按 Asia/Shanghai 解释
FALLBACK_TS = datetime(2025, 1, 1, 0, 0, 0)

CONN = dict(
    host=os.environ.get("PGHOST", "127.0.0.1"),
    port=int(os.environ.get("PGPORT", "5433")),
    user=os.environ.get("PGUSER", "postgres"),
    password=os.environ.get("PGPASSWORD", "pg-test-2026"),
    dbname=os.environ.get("PGDATABASE", "traffic"),
    client_encoding="UTF8",
    options="-c search_path=jl_data01",
)

# 每张表：old_key 表达式 + 事件时间表达式（用于雪花排序与时间戳位）
ALLOC_SPECS = [
    ("ods_rt_szdn_snapshot_flow_addcode", "big_id", "coalesce(snapshottime, loadtime)"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "big_id::text", "headcapturetime"),
    ("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "big_id::text", "snapshottime"),
    ("ods_lwzxsfsj_fee_records_01", "big_id", "transtime"),
    ("ods_lwzxsfsj_fee_station_enter_01", "big_id::text", "entime"),
    ("ods_lwzxsfsj_fee_station_exit_01", "big_id", "extime"),
    ("ods_szdn_province_border_vehicle_weight_newstructure", "datauuid", '"checkTime"'),
    ("ods_cxzt_fwqclls", "big_id::text", "crosstime"),
    ("zdata_trail_fitting", "cid", "extime"),
    ("search_sync_outbox", "id::text", "event_time"),
]


def run_sql_file(path: str) -> None:
    env = dict(os.environ)
    env.setdefault("PGPASSWORD", CONN["password"])
    env.setdefault("PGCLIENTENCODING", "UTF8")
    cmd = [
        "psql", "-h", str(CONN["host"]), "-p", str(CONN["port"]), "-U", CONN["user"],
        "-d", CONN["dbname"], "-v", "ON_ERROR_STOP=1", "-q", "-f", path,
    ]
    res = subprocess.run(cmd, env=env, capture_output=True, text=True)
    if res.returncode != 0:
        sys.stderr.write(res.stdout + res.stderr)
        raise SystemExit(f"psql failed: {path}")
    print(f"[sql] ok {os.path.basename(path)}")


def ts_to_ms(ts) -> int:
    if ts is None:
        ts = FALLBACK_TS
    if ts.tzinfo is None:
        ts = ts.replace(tzinfo=SH_TZ)
    ms = int(round(ts.timestamp() * 1000))
    return max(ms, EPOCH_MS)


def snowflake(ms: int, worker: int, seq: int) -> int:
    return ((ms - EPOCH_MS) << 22) | ((worker & 1023) << 12) | (seq & 4095)


def allocate_ids(conn) -> dict:
    """为 10 张 legacy 表分配雪花 big_id；返回每表数量。"""
    stats = {}
    with conn.cursor() as cur:
        # backend 合并的 200 行称重流水 datauuid 为 NULL；按整行内容生成确定性业务键，避免 old_key 重复
        cur.execute("""
            UPDATE jl_data01.ods_szdn_province_border_vehicle_weight_newstructure t
               SET datauuid = md5('weight-null:' || row_to_json(t)::text)
             WHERE t.datauuid IS NULL
        """)
        conn.commit()
        cur.execute("TRUNCATE opt2_id_alloc, opt2_id_map")
        for table, key_expr, ts_expr in ALLOC_SPECS:
            cur.execute(
                f"SELECT {key_expr}, {ts_expr} FROM jl_data01.{table} "
                f"ORDER BY {ts_expr} NULLS LAST, {key_expr}"
            )
            rows = cur.fetchall()
            last_ms = None
            seq = 0
            batch = []
            for old_key, ts in rows:
                ms = ts_to_ms(ts)
                if last_ms is None or ms > last_ms:
                    last_ms = ms
                    seq = 0
                else:
                    seq += 1
                    if seq > 4095:
                        last_ms += 1
                        seq = 0
                new_id = snowflake(last_ms, 0, seq)
                reason = "snowflake_pk_backfill"
                if table == "ods_rt_szdn_snapshot_flow_addcode" and not str(old_key).isdigit():
                    reason = "legacy_bigid_hex32→snowflake"
                elif table in ("ods_szdn_province_border_vehicle_weight_newstructure", "ods_cxzt_fwqclls"):
                    reason = "business_datauuid→snowflake_pk"
                elif table == "zdata_trail_fitting":
                    reason = "cid→snowflake_pk"
                elif table == "search_sync_outbox":
                    reason = "legacy_outbox_id→snowflake_pk"
                batch.append((table, str(old_key), new_id, reason))
            cur.executemany(
                "INSERT INTO opt2_id_alloc (table_name, old_key, new_big_id, event_ts) "
                "VALUES (%s, %s, %s, to_timestamp(%s / 1000.0))",
                [(t, k, n, ((n >> 22) & 2199023255551) + EPOCH_MS) for t, k, n, _ in batch],
            )
            cur.executemany(
                "INSERT INTO opt2_id_map (table_name, old_key, new_big_id, reason) VALUES (%s, %s, %s, %s)",
                batch,
            )
            stats[table] = len(batch)
            print(f"[alloc] {table}: {len(batch)}")
        conn.commit()
    return stats


# ---------------- 轨迹点 codec v2（与 car-monit-lakehouse/scripts/pg18-flow-opt.py 一致） ----------------
def _put_uvarint(buf: bytearray, v: int) -> None:
    if v < 0:
        raise ValueError("uvarint negative")
    while True:
        b = v & 0x7F
        v >>= 7
        if v:
            buf.append(b | 0x80)
        else:
            buf.append(b)
            return


def _zz(v: int) -> int:
    return (v << 1) if v >= 0 else ((-v) << 1) - 1


def _unzz(u: int) -> int:
    return (u >> 1) if not (u & 1) else -((u + 1) >> 1)


def _get_uvarint(blob: bytes, off: int):
    shift = 0
    val = 0
    while True:
        if off >= len(blob):
            raise ValueError("truncated varint")
        b = blob[off]
        off += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, off
        shift += 7
        if shift > 70:
            raise ValueError("varint too long")


def encode_trailpoints_v2(points):
    out = bytearray(b"\x02")
    out.append(len(points))
    prev_t = None
    prev_lon = prev_lat = 0
    for p in points:
        t = int(p["t_ms"])
        if prev_t is None:
            _put_uvarint(out, _zz(t))
        else:
            _put_uvarint(out, _zz(t - prev_t))
        u = p["uuid16"]
        if len(u) != 16:
            raise ValueError("point uuid must be 16 bytes")
        out += u
        _put_uvarint(out, int(p["loc_id"]))
        lon, lat = int(p["lon_i"]), int(p["lat_i"])
        if prev_t is None:
            _put_uvarint(out, _zz(lon))
            _put_uvarint(out, _zz(lat))
        else:
            _put_uvarint(out, _zz(lon - prev_lon))
            _put_uvarint(out, _zz(lat - prev_lat))
        spd = int(p["speed"])
        out.append(255 if spd < 0 else min(spd, 254))
        out.append((int(p["state"]) & 3) | ((int(p["direction"]) & 3) << 2)
                   | ((int(p.get("flags", 0)) & 3) << 4))
        prev_t, prev_lon, prev_lat = t, lon, lat
    return bytes(out)


def decode_trailpoints_v2(blob: bytes):
    if not blob or blob[0] != 2:
        raise ValueError("bad trailpoints v2 codec version")
    n = blob[1]
    off = 2
    out = []
    prev_t = None
    prev_lon = prev_lat = 0
    for _ in range(n):
        u, off = _get_uvarint(blob, off)
        dt = _unzz(u)
        t = dt if prev_t is None else prev_t + dt
        if off + 16 > len(blob):
            raise ValueError("truncated uuid")
        pu = blob[off:off + 16]
        off += 16
        loc, off = _get_uvarint(blob, off)
        ulon, off = _get_uvarint(blob, off)
        ulat, off = _get_uvarint(blob, off)
        dlon, dlat = _unzz(ulon), _unzz(ulat)
        lon = dlon if prev_t is None else prev_lon + dlon
        lat = dlat if prev_t is None else prev_lat + dlat
        if off + 2 > len(blob):
            raise ValueError("truncated point tail")
        spd = blob[off]
        packed = blob[off + 1]
        off += 2
        out.append({
            "t_ms": t, "uuid16": pu, "loc_id": loc, "lon_i": lon, "lat_i": lat,
            "speed": -1 if spd == 255 else spd,
            "state": packed & 3, "direction": (packed >> 2) & 3,
            "flags": (packed >> 4) & 3,
        })
        prev_t, prev_lon, prev_lat = t, lon, lat
    if off != len(blob):
        raise ValueError("trailing bytes")
    return out


# 轨迹点 stateType → 2 位 state + flags bit0 扩展（0..5 无损）
STATE_TYPE_INDEX = {
    "ZdTrails:FeeRecord": 0,
    "ZdTrails:GantryCapture": 1,
    "ZdTrails:StationCapture": 2,
    "ZdTrails:ProvCapture": 3,
    "ZdTrails:BorderWeighing": 4,
    "ZdTrails:ServiceArea": 5,
    "ZdTrails:ServiceAreaCapture": 5,
}
PLATE_RE = re.compile(r"^[\u4e00-\u9fff][A-Z][A-Z0-9]{4,6}$")


def transform_weight(conn) -> None:
    with conn.cursor() as cur:
        cur.execute("SELECT name, location_code, location_id FROM dim_location")
        loc_by_name, loc_by_code = {}, {}
        for name, code, lid in cur.fetchall():
            if name:
                loc_by_name.setdefault(name, lid)
            if code:
                loc_by_code.setdefault(code, lid)
        cur.execute("SELECT raw_value, code FROM opt2_code_map WHERE domain='vehicle_color'")
        vc = dict(cur.fetchall())
        cur.execute("SELECT raw_value, code FROM opt2_code_map WHERE domain='vehicle_type'")
        vt = dict(cur.fetchall())
        cur.execute("SELECT raw_value, code FROM opt2_code_map WHERE domain='datasource'")
        ds = dict(cur.fetchall())
        cur.execute("SELECT raw_value, code FROM opt2_code_map WHERE domain='data_type'")
        dt = dict(cur.fetchall())

        cur.execute(
            """SELECT w.datauuid, a.new_big_id, w."checkTime", w.load_time, w."siteId", w.location,
                      w."driveNo", w."plateColorCode", w."plateTypeCode", w."vehicleColorCode",
                      w."vehicleTypeCode", w."vehicleSpeed", w."isOverweight", w."axleNum",
                      w."overWeight", w."vehicleWeight", w."limitWeight", w."axleModel",
                      w."loadRate", w.grade_level, w."dataSource", w."dataType", w."plateNo",
                      w."axleArray", w."weighingImagesArry"
               FROM ods_szdn_province_border_vehicle_weight_newstructure w
               JOIN opt2_id_alloc a ON a.table_name='ods_szdn_province_border_vehicle_weight_newstructure'
                                   AND a.old_key = w.datauuid"""
        )
        rows = cur.fetchall()
        out = []
        dirty_plates = []
        bad_axle = 0
        for r in rows:
            (datauuid, big_id, check_time, load_time, site_id, location, drive_no,
             plate_color, plate_type, vehicle_color, vehicle_type, vehicle_speed,
             is_overweight, axle_num, over_weight, vehicle_weight, limit_weight,
             axle_model, load_rate, grade_level, data_source, data_type, plate_no,
             axle_array, weighing_images_raw) = r
            weighing_images = None
            if weighing_images_raw:
                json.loads(weighing_images_raw)  # 校验为合法 JSON，非法则抛错
                weighing_images = weighing_images_raw
            arr = json.loads(axle_array) if axle_array else []
            buf = bytearray([len(arr) & 0xFF])
            for a in arr:
                w = int(a.get("axleInfo"))
                if w < 0 or w > 65535:
                    # backend 合并样本存在负值/超限轴重，按 uint16 边界钳制并计数，保留整行流水
                    bad_axle += 1
                    w = 0 if w < 0 else 65535
                buf += struct.pack(">H", w)
            plate = plate_no.strip() if plate_no else None
            if plate and not PLATE_RE.match(plate):
                dirty_plates.append(plate)
                plate = None
            loc_id = loc_by_name.get(location) or loc_by_code.get("bwlocation:" + str(location))
            out.append((
                big_id, datauuid, check_time, load_time,
                int(site_id) if site_id and str(site_id).isdigit() else None,
                loc_id,
                int(drive_no) if drive_no is not None else None,
                int(plate_color) if plate_color and str(plate_color).isdigit() else None,
                int(plate_type) if plate_type and str(plate_type).isdigit() else None,
                vc.get(vehicle_color), vt.get(vehicle_type),
                int(vehicle_speed) if vehicle_speed is not None else None,
                bool(is_overweight), int(axle_num) if axle_num is not None else None,
                int(over_weight) if over_weight is not None else None,
                int(vehicle_weight) if vehicle_weight is not None else None,
                int(limit_weight) if limit_weight is not None else None,
                int(axle_model) if axle_model is not None else None,
                int(round(float(load_rate) * 10000)) if load_rate is not None else None,
                int(grade_level) if grade_level is not None else None,
                ds.get(data_source), dt.get(data_type), plate, bytes(buf), weighing_images,
            ))
        cur.executemany(
            """INSERT INTO ods_szdn_province_border_vehicle_weight_newstructure_opt2
               (big_id, datauuid, check_time, load_time, site_id, location_id, lane_no,
                plate_color, plate_type, vehicle_color, vehicle_type, vehicle_speed,
                is_overweight, axle_num, over_weight, vehicle_weight, limit_weight,
                axle_model, load_rate, grade_level, data_source, data_type, plate, axle_weights_bin,
                weighing_images)
               VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s::jsonb)""",
            out,
        )
        if dirty_plates:
            from collections import Counter
            for val, cnt in Counter(dirty_plates).items():
                cur.execute(
                    "INSERT INTO opt2_unmapped (table_name, column_name, raw_value, row_count, resolution) "
                    "VALUES ('ods_szdn_province_border_vehicle_weight_newstructure','plateNo',%s,%s,%s)",
                    (val, cnt, "非法车牌→plate 置 NULL（保留行与 axle_weights_bin）"),
                )
        conn.commit()
        print(f"[weight] rows={len(out)} dirty_plate_rows={len(dirty_plates)} bad_axle={bad_axle}")


def transform_trail(conn) -> None:
    with conn.cursor() as cur:
        cur.execute("SELECT location_code, name, location_id, lon, lat FROM dim_location")
        by_code, by_name = {}, {}
        for code, name, lid, lon, lat in cur.fetchall():
            if code:
                by_code.setdefault(code, (lid, lon, lat))
            if name:
                by_name.setdefault(name, (lid, lon, lat))
        cur.execute("SELECT toll_code, toll_id FROM dim_toll")
        toll = dict(cur.fetchall())

        cur.execute(
            """SELECT t.cid, a.new_big_id, t.extime, t.entime, t.enaxlecount,
                      t.entollstationid, t.extollstationid, t.entolllaneid, t.extolllaneid,
                      t.envehicleclass, t.exvehicleclass, t.envehicletype, t.exvehicletype,
                      t.enweight, t.exweight, t.trailtype, t.envehicleid, t.exvehicleid,
                      t.trailpoints
               FROM zdata_trail_fitting t
               JOIN opt2_id_alloc a ON a.table_name='zdata_trail_fitting' AND a.old_key = t.cid"""
        )
        rows = cur.fetchall()
        out = []
        unmatched_loc = []
        total_points = 0
        for r in rows:
            (cid, big_id, extime, entime, enaxlecount, en_station, ex_station,
             en_lane, ex_lane, en_vclass, ex_vclass, en_vtype, ex_vtype,
             en_weight, ex_weight, trail_type, en_plate, ex_plate, points_arr) = r
            lane_re = re.compile(r"(\d{2})$")
            def lane(v):
                if not v:
                    return None
                m = lane_re.search(v.strip())
                return int(m.group(1)) if m else None
            pts = []
            for el in points_arr or []:
                p = json.loads(el)
                st = p.get("stateType")
                idx = STATE_TYPE_INDEX.get(st)
                if idx is None:
                    raise ValueError(f"unknown stateType {st!r} in cid {cid}")
                lid_ref = p.get("locationId")
                code_ref = p.get("locationCode")
                hit = None
                for k, table in ((lid_ref, by_code), (code_ref, by_code), (lid_ref, by_name), (code_ref, by_name)):
                    if k is not None and k in table:
                        hit = table[k]
                        break
                if hit is None:
                    unmatched_loc.append((cid, lid_ref, code_ref))
                    continue
                loc_id, dlon, dlat = hit
                coord_missing = False
                if p.get("lon") is not None and p.get("lat") is not None:
                    lon_i = int(round(float(p["lon"]) * 1000000))
                    lat_i = int(round(float(p["lat"]) * 1000000))
                elif dlon is not None and dlat is not None:
                    lon_i, lat_i = int(dlon), int(dlat)
                else:
                    lon_i = lat_i = 0
                    coord_missing = True
                ct = str(p["captureTime"]).replace("Z", "+00:00")
                dtv = datetime.fromisoformat(ct)
                if dtv.tzinfo is None:
                    dtv = dtv.replace(tzinfo=SH_TZ)
                t_ms = int(round(dtv.timestamp() * 1000))
                pu = str(p["pointUuid"]).replace("-", "")
                uuid16 = bytes.fromhex(pu)
                spd = p.get("speed")
                speed = int(spd) if spd is not None else -1
                direction = int(p.get("direction") or 0) & 3
                flags = ((idx >> 2) & 1) | ((1 if coord_missing else 0) << 1)
                pts.append({
                    "t_ms": t_ms, "uuid16": uuid16, "loc_id": loc_id,
                    "lon_i": lon_i, "lat_i": lat_i, "speed": speed,
                    "state": idx & 3, "direction": direction, "flags": flags,
                })
            blob = encode_trailpoints_v2(pts) if pts else b"\x02\x00"
            total_points += len(pts)
            plate = (ex_plate or en_plate or "").split("_")[0].strip() or None
            cid_bytes = bytes.fromhex(cid.replace("-", ""))
            out.append((
                big_id, extime, entime,
                toll.get(en_station), toll.get(ex_station),
                lane(en_lane), lane(ex_lane),
                enaxlecount, en_vclass, ex_vclass, en_vtype, ex_vtype,
                en_weight, ex_weight, trail_type, len(pts),
                plate[:16] if plate else None, blob, cid_bytes,
            ))
        cur.executemany(
            """INSERT INTO zdata_trail_fitting_opt2
               (big_id, extime, entime, en_station_id, ex_station_id, en_lane_id, ex_lane_id,
                en_axle_count, en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type,
                en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin, cid)
               VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
            out,
        )
        if unmatched_loc:
            for cid, lid, code in unmatched_loc[:50]:
                cur.execute(
                    "INSERT INTO opt2_unmapped (table_name, column_name, raw_value, row_count, resolution) "
                    "VALUES ('zdata_trail_fitting','point.locationId',%s,1,%s)",
                    (f"{lid}|{code}", "dim_location 未匹配→点被跳过"),
                )
        conn.commit()
        print(f"[trail] rows={len(out)} points_encoded={total_points} unmatched_points={len(unmatched_loc)}")


def write_progress(conn) -> None:
    pairs = [
        ("ods_rt_szdn_snapshot_flow_addcode", "ods_rt_szdn_snapshot_flow_addcode_opt2"),
        ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2"),
        ("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2"),
        ("ods_lwzxsfsj_fee_records_01", "ods_lwzxsfsj_fee_records_01_opt2"),
        ("ods_lwzxsfsj_fee_station_enter_01", "ods_lwzxsfsj_fee_station_enter_01_opt2"),
        ("ods_lwzxsfsj_fee_station_exit_01", "ods_lwzxsfsj_fee_station_exit_01_opt2"),
        ("ods_szdn_province_border_vehicle_weight_newstructure", "ods_szdn_province_border_vehicle_weight_newstructure_opt2"),
        ("ods_cxzt_fwqclls", "ods_cxzt_fwqclls_opt2"),
        ("zdata_trail_fitting", "zdata_trail_fitting_opt2"),
        ("search_sync_outbox", "search_sync_outbox_opt2"),
    ]
    ext_pairs = [
        ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext_opt2"),
        ("ods_lwzxsfsj_fee_records_01", "ods_lwzxsfsj_fee_records_01_ext_opt2"),
        ("ods_lwzxsfsj_fee_station_enter_01", "ods_lwzxsfsj_fee_station_enter_01_ext_opt2"),
        ("ods_lwzxsfsj_fee_station_exit_01", "ods_lwzxsfsj_fee_station_exit_01_ext_opt2"),
    ]
    with conn.cursor() as cur:
        for legacy, opt2 in pairs + ext_pairs:
            is_ext = (legacy, opt2) in ext_pairs
            pk_col = "id" if opt2 == "search_sync_outbox_opt2" else "big_id"
            cur.execute(f"SELECT count(*) FROM jl_data01.{legacy}")
            lc = cur.fetchone()[0]
            cur.execute(f"SELECT count(*) FROM jl_data01.{opt2}")
            oc = cur.fetchone()[0]
            cur.execute(f"SELECT md5(coalesce(string_agg({pk_col}::text, ',' ORDER BY {pk_col}), '')) FROM jl_data01.{opt2}")
            ck = cur.fetchone()[0]
            if is_ext:
                status = "OK" if oc == lc else ("EXT_SPARSE_OK" if oc < lc else "EXT_MISMATCH")
            else:
                status = "OK" if lc == oc else "MISMATCH"
            cur.execute(
                "INSERT INTO opt2_migration_progress (table_name, legacy_rows, opt2_rows, checksum, status) "
                "VALUES (%s,%s,%s,%s,%s) ON CONFLICT (table_name) DO UPDATE SET "
                "legacy_rows=EXCLUDED.legacy_rows, opt2_rows=EXCLUDED.opt2_rows, "
                "checksum=EXCLUDED.checksum, status=EXCLUDED.status, finished_at=now()",
                (opt2, lc, oc, ck, status),
            )
        conn.commit()


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--skip-ddl", action="store_true")
    ap.add_argument("--skip-dict", action="store_true")
    ap.add_argument("--only", default="")
    args = ap.parse_args()
    only = set(x.strip() for x in args.only.split(",") if x.strip())

    with psycopg.connect(**CONN) as conn:
        if not args.skip_ddl:
            run_sql_file(os.path.join(SQL_DIR, "001_shadow_ddl.sql"))
        if not args.skip_dict:
            run_sql_file(os.path.join(SQL_DIR, "002_dict_seed.sql"))
        if not only or "alloc" in only:
            allocate_ids(conn)
        if not only or "ods" in only:
            run_sql_file(os.path.join(SQL_DIR, "003_transform_ods.sql"))
        if not only or "weight" in only:
            transform_weight(conn)
        if not only or "trail" in only:
            transform_trail(conn)
        # 运行时只读解码辅助函数（IP/轴重/轨迹 codec v2），供 API MyBatis 与 JdbcTemplate 调用
        run_sql_file(os.path.join(SQL_DIR, "007_runtime_helpers.sql"))
        write_progress(conn)


if __name__ == "__main__":
    main()

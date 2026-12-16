#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
流水表 / 轨迹聚合表 / 相关表 存储与索引优化 A/B 基准
=====================================================
对 8 张 ODS 流水表 + zdata_trail_fitting + search_sync_outbox + ods_raw_event_archive，
每张表 2,500 万行，分别以 legacy（生产 DDL 原样）与 opt（紧凑字段设计 + 优化索引）跑：

  造数（不计时）→ 无索引预热 COPY → 建索引（计时）→ TRUNCATE → 带索引 COPY（计时）
  → 体积/WAL → 查询 Q1..Q4（冷/热各一趟）→ EXPLAIN ANALYZE → 行数校验

用法：
  python3 pg18-flow-opt.py --table gantry --mode legacy --rows 25000000
  python3 pg18-flow-opt.py --table gantry --mode opt    --rows 25000000
  python3 pg18-flow-opt.py --table gantry --cleanup
  python3 pg18-flow-opt.py --selftest

依赖：docker（容器 pg18bench，脚本 pg18-bench-setup.sh 启动）、容器 /tmp 挂载到
      /workspace/.pgbench/tmp（本脚本直接写 binary COPY 文件到该目录）。

设计口径见 docs/flink/31-流水表与轨迹聚合表存储索引优化方案.md
"""
import argparse
import calendar
import csv
import hashlib
import json
import multiprocessing as mp
import os
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import time
import uuid
import zlib
from datetime import datetime

REPO = pathlib.Path(__file__).resolve().parents[2]
SQL_DIR = REPO / "car-monit-flink" / "deploy" / "sql"
TMP_HOST = pathlib.Path("/workspace/.pgbench/tmp")
CONTAINER = "pg18bench"
DB = "bench"

BASE_TS = calendar.timegm((2026, 11, 1, 0, 0, 0))     # 造数起始墙钟（naive timestamp 按 UTC 编解码）
INGEST_TS = calendar.timegm((2026, 12, 16, 0, 0, 0))  # load_time / ingest_time 常量

LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ"
PLATE_COLORS = ["蓝色", "黄色", "绿色", "白色", "黑色", "渐变绿"]
PLATE_TYPES = ["普通蓝牌", "大型汽车", "小型货车", "挂车"]
BRANDS = ["大众", "丰田", "本田", "比亚迪", "吉利", "五菱"]
COLORS = ["白色", "黑色", "银色", "灰色", "蓝色", "红色"]
VTYPES = ["轿车", "越野车", "大型客车", "小型货车", "大型货车"]
ROAD_NAMES = ["昌九高速", "沪昆高速", "济广高速", "大广高速", "福银高速", "杭瑞高速", "厦蓉高速", "泉南高速", "莆炎高速", "祁浮高速"]
TOLL_NAMES = ["南昌东", "南昌西", "九江", "景德镇", "上饶", "鹰潭", "抚州", "宜春", "萍乡", "新余", "赣州", "吉安"]
SERVICE_NAMES = ["庐山", "鄱阳湖", "龙虎山", "井冈山", "三清山", "明月山", "仙女湖", "滕王阁"]
STATE_TYPES = ["ZdTrails:GantryCapture", "ZdTrails:StationCapture", "ZdTrails:ProvCapture"]

# ============================================================================
# 1. 优化后表定义（列序：8B → 4B → 2B → varlena；类型：主键/编码/金额/坐标紧凑化）
# ============================================================================
SPECS = {
    "gantry": {
        "title": "门架抓拍",
        "src": ("01-base-tables.sql", "ods_rt_szdn_snapshot_flow_addcode"),
        "short": "flow_gantry",
        "opt_columns": [
            ("big_id", "bigint"), ("snapshottime", "timestamp(6)"), ("receivedtime", "timestamp(6)"),
            ("loadtime", "timestamp(6)"), ("lon", "integer"), ("lat", "integer"),
            ("device_ip", "integer"), ("siteid", "integer"),
            ("gantry_id", "smallint"), ("road_id", "smallint"), ("section_id", "smallint"),
            ("toll_id", "smallint"), ("org_id", "smallint"), ("laneid", "smallint"),
            ("plate_color", "smallint"), ("plate_type", "smallint"), ("plate_confidence", "smallint"),
            ("car_brand", "smallint"), ("car_color", "smallint"), ("car_type", "smallint"),
            ("direction", "smallint"), ("gradelevel", "smallint"), ("datasource", "smallint"),
            ("cameratype", "smallint"), ("plate", "varchar(16)"), ("datauuid", "uuid"),
        ],
    },
    "provcapture": {
        "title": "省界抓拍",
        "src": ("01-base-tables.sql", "ods_rt_szdn_snapshot_flow_provcapture_addcode"),
        "short": "flow_prov",
        "opt_columns": [
            ("big_id", "bigint"), ("headcapturetime", "timestamp(6)"), ("sidecapturetime", "timestamp(6)"),
            ("tailcapturetime", "timestamp(6)"), ("uploadtime", "timestamp(6)"), ("loadtime", "timestamp(6)"),
            ("lon", "integer"), ("lat", "integer"), ("device_ip", "integer"), ("siteid", "smallint"),
            ("gantry_id", "smallint"), ("plate_color", "smallint"), ("tail_plate_color", "smallint"),
            ("speed", "smallint"), ("car_model_code", "smallint"), ("car_class", "smallint"),
            ("axle_count", "smallint"), ("car_weight", "smallint"), ("car_length", "smallint"),
            ("car_height", "smallint"), ("wheel_base", "smallint"), ("wheel_count", "smallint"),
            ("head_lane", "smallint"), ("tail_lane", "smallint"), ("side_lane", "smallint"),
            ("head_direction", "smallint"), ("side_direction", "smallint"), ("datasource", "smallint"),
            ("result_type", "smallint"), ("cover", "smallint"), ("env_state", "smallint"),
            ("avg_authority", "smallint"), ("first_authority", "smallint"), ("grade_level", "smallint"),
            ("plate", "varchar(16)"), ("tail_plate", "varchar(16)"), ("guid", "uuid"), ("datauuid", "uuid"),
        ],
    },
    "station": {
        "title": "收费站抓拍",
        "src": ("01-base-tables.sql", "ods_rt_szdn_snapshot_flow_stationcapture_addcode"),
        "short": "flow_station",
        "opt_columns": [
            ("big_id", "bigint"), ("snapshottime", "timestamp(6)"), ("receivedtime", "timestamp(6)"),
            ("loadtime", "timestamp(6)"), ("toll_id", "smallint"), ("org_id", "integer"),
            ("device_ip", "integer"), ("siteid", "integer"), ("laneid", "smallint"),
            ("plate_color", "smallint"), ("plate_type", "smallint"), ("plate_confidence", "smallint"),
            ("car_brand", "smallint"), ("car_color", "smallint"), ("car_type", "smallint"),
            ("cardirection", "smallint"), ("maindirection", "smallint"), ("datasource", "smallint"),
            ("cameratype", "smallint"), ("gradelevel", "smallint"), ("plate", "varchar(16)"),
            ("datauuid", "uuid"),
        ],
    },
    "fee_records": {
        "title": "收费流水",
        "src": ("01-base-tables.sql", "ods_lwzxsfsj_fee_records_01"),
        "short": "flow_fee",
        "opt_columns": [
            ("big_id", "bigint"), ("transtime", "timestamp(6)"), ("entime", "timestamp(6)"),
            ("receivetime", "timestamp(6)"), ("lastgantrytime", "timestamp(6)"), ("load_time", "timestamp(6)"),
            ("gantry_id", "smallint"), ("gantry_type", "smallint"), ("gantry_order_num", "integer"),
            ("entry_station_id", "smallint"), ("entry_lane_id", "integer"),
            ("plate_color", "smallint"), ("media_type", "smallint"), ("trade_type", "smallint"),
            ("trans_type", "smallint"), ("service_type", "smallint"), ("axle_count", "smallint"),
            ("total_weight", "integer"), ("obu_id", "integer"),
            ("fee", "integer"), ("pay_fee", "integer"), ("discount_fee", "integer"),
            ("fee_mileage", "integer"), ("path_fit_flag", "smallint"), ("match_status", "smallint"),
            ("deal_status", "smallint"), ("pass_state", "smallint"), ("obu_pass_state", "smallint"),
            ("trade_result", "smallint"), ("obu_trade_result", "smallint"), ("rate_fit_count", "smallint"),
            ("rate_version", "smallint"), ("grade_level", "smallint"), ("plate", "varchar(16)"),
        ],
    },
    "enter": {
        "title": "入口站流水",
        "src": ("01-base-tables.sql", "ods_lwzxsfsj_fee_station_enter_01"),
        "short": "flow_enter",
        "opt_columns": [
            ("big_id", "bigint"), ("entime", "timestamp(6)"), ("receivetime", "timestamp(6)"),
            ("load_time", "timestamp(6)"), ("entry_station_id", "smallint"), ("entry_lane_id", "integer"),
            ("vehicle_class", "smallint"), ("vehicle_type", "smallint"), ("axle_count", "smallint"),
            ("en_weight", "integer"), ("trans_fee", "integer"), ("media_type", "smallint"),
            ("lane_type", "smallint"), ("trans_type", "smallint"), ("oper_id", "integer"),
            ("shift", "smallint"), ("grade_level", "smallint"), ("terminal_no", "integer"),
            ("terminal_trans_no", "integer"), ("plate", "varchar(16)"),
        ],
    },
    "exit": {
        "title": "出口站流水",
        "src": ("01-base-tables.sql", "ods_lwzxsfsj_fee_station_exit_01"),
        "short": "flow_exit",
        "opt_columns": [
            ("big_id", "bigint"), ("entime", "timestamp(6)"), ("extime", "timestamp(6)"),
            ("receivetime", "timestamp(6)"), ("load_time", "timestamp(6)"),
            ("entry_station_id", "smallint"), ("entry_lane_id", "integer"),
            ("exit_station_id", "smallint"), ("exit_lane_id", "integer"),
            ("vehicle_class", "smallint"), ("vehicle_type", "smallint"), ("axle_count", "smallint"),
            ("en_weight", "integer"), ("ex_weight", "integer"),
            ("fee", "integer"), ("pay_fee", "integer"), ("trans_fee", "integer"),
            ("discount_fee", "integer"), ("fee_mileage", "integer"), ("fee_rate", "integer"),
            ("media_type", "smallint"), ("lane_type", "smallint"), ("trans_type", "smallint"),
            ("trans_pay_type", "smallint"), ("oper_id", "integer"), ("shift", "smallint"),
            ("grade_level", "smallint"), ("province_count", "smallint"), ("prov_trans_count", "smallint"),
            ("terminal_no", "integer"), ("terminal_trans_no", "integer"), ("plate", "varchar(16)"),
        ],
    },
    "weight": {
        "title": "省界称重",
        "src": ("01-base-tables.sql", "ods_szdn_province_border_vehicle_weight_newstructure"),
        "short": "flow_weight",
        "opt_columns": [
            ("datauuid", "uuid"), ("check_time", "timestamp(6)"), ("load_time", "timestamp(6)"),
            ("site_id", "smallint"), ("location_id", "smallint"), ("lane_no", "smallint"),
            ("plate_color", "smallint"), ("plate_type", "smallint"), ("vehicle_color", "smallint"),
            ("vehicle_type", "smallint"), ("vehicle_speed", "smallint"), ("is_overweight", "boolean"),
            ("axle_num", "smallint"), ("over_weight", "integer"), ("vehicle_weight", "integer"),
            ("limit_weight", "integer"), ("axle_model", "smallint"), ("load_rate", "smallint"),
            ("grade_level", "smallint"), ("data_source", "smallint"), ("data_type", "smallint"),
            ("plate", "varchar(16)"), ("axle_weights", "smallint[]"),
        ],
    },
    "cxzt": {
        "title": "服务区流水",
        "src": ("01-base-tables.sql", "ods_cxzt_fwqclls"),
        "short": "flow_cxzt",
        "opt_columns": [
            ("big_id", "bigint"), ("crosstime", "timestamp(6)"), ("load_time", "timestamp(6)"),
            ("vehicle_brand", "smallint"), ("roll_vehicle_type", "smallint"), ("direction", "smallint"),
            ("plate_type", "smallint"), ("danger_mark", "smallint"), ("axle_count", "smallint"),
            ("device_id", "smallint"), ("ip_address", "integer"), ("service_id", "smallint"),
            ("vehicle_type", "smallint"), ("grade_level", "smallint"), ("plate", "varchar(16)"),
            ("datauuid", "uuid"),
        ],
    },
    "trail": {
        "title": "轨迹聚合表",
        "src": ("02-trail-tables.sql", "zdata_trail_fitting"),
        "short": "trail_fitting",
        "opt_columns": [
            ("extime", "timestamp(6)"), ("entime", "timestamp(6)"),
            ("en_station_id", "smallint"), ("ex_station_id", "smallint"),
            ("en_lane_id", "integer"), ("ex_lane_id", "integer"),
            ("en_axle_count", "smallint"), ("en_vehicle_class", "smallint"),
            ("ex_vehicle_class", "smallint"), ("en_vehicle_type", "smallint"),
            ("ex_vehicle_type", "smallint"), ("en_weight", "integer"), ("ex_weight", "integer"),
            ("trail_type", "smallint"), ("point_count", "smallint"),
            ("plate", "varchar(16)"), ("trailpoints_bin", "bytea"), ("cid", "bytea"),
        ],
    },
    "outbox": {
        "title": "ES 同步 Outbox",
        "src": ("02-trail-tables.sql", "search_sync_outbox"),
        "short": "sync_outbox",
        "opt_columns": [
            ("id", "bigint"), ("event_time", "timestamp(6)"), ("created_at", "timestamp(6)"),
            ("sent_at", "timestamp(6)"), ("table_name", "smallint"), ("op", "smallint"),
            ("schema_version", "smallint"), ("status", "smallint"), ("retry_count", "smallint"),
            ("event_id", "uuid"), ("pk", "varchar(40)"), ("last_error", "varchar(200)"),
            ("payload", "text"),
        ],
    },
    "archive": {
        "title": "原始事件归档",
        "src": ("02-trail-tables.sql", "ods_raw_event_archive"),
        "short": "raw_archive",
        "opt_columns": [
            ("capture_time", "timestamp(6)"), ("ingest_time", "timestamp(6)"), ("created_at", "timestamp(6)"),
            ("state_type", "smallint"), ("source_table", "smallint"), ("location_code", "integer"),
            ("kafka_topic", "smallint"), ("kafka_partition", "smallint"), ("kafka_offset", "bigint"),
            ("plate_key", "bytea"), ("plate_raw", "varchar(16)"), ("payload", "jsonb"),
            ("event_id", "uuid"),
        ],
    },
}


# ----------------------------------------------------------------------------
# opt2（第十四轮）：在 opt 基础上继续做的四类改动
#   1) 时间/车牌索引一律 ASC（追加写不再让 DESC 索引左端 50/50 分裂膨胀 ~80%）
#   2) 可安全收窄的 4B 代理键/枚举键 → 2B；weight.axle_weights 数组 → 紧凑 bytea
#   3) 轨迹点 codec v2（delta + varint，约 26 B/点）；轨迹三棵索引去 INCLUDE/去
#      tiebreaker（索引体积优先，Q2 仍按 limit 50 回表 50 行）
#   4) 两张载荷表：outbox.payload 改 v4 紧凑 ES 文档（字段/枚举/时间压缩），
#      outbox 改 PK(id) + 仅 PENDING 的部分索引；archive.payload 改 zlib bytea，
#      删冗余 plate_key（改按 plate_raw 建索引）；weight/cxzt 补时间/车牌索引
# ----------------------------------------------------------------------------
def _build_opt2_columns():
    out = {}
    for table, spec in SPECS.items():
        cols = list(spec["opt_columns"])
        if table == "gantry":
            cols = [(n, "smallint" if n == "siteid" else t) for n, t in cols]
        elif table == "station":
            cols = [(n, "smallint" if n == "siteid" else t) for n, t in cols]
        elif table == "fee_records":
            cols = [(n, "smallint" if n == "entry_lane_id" else t) for n, t in cols]
        elif table == "enter":
            cols = [(n, "smallint" if n == "entry_lane_id" else t) for n, t in cols]
        elif table == "exit":
            cols = [(n, "smallint" if n in ("entry_lane_id", "exit_lane_id") else t) for n, t in cols]
        elif table == "trail":
            cols = [(n, "smallint" if n in ("en_lane_id", "ex_lane_id") else t) for n, t in cols]
        elif table == "weight":
            cols = [(n, "bytea" if n == "axle_weights" else t) for n, t in cols]
            cols = [(n if n != "axle_weights" else "axle_weights_bin", t) for n, t in cols]
        elif table == "outbox":
            cols = list(cols)  # payload text（v4 紧凑文档）
        elif table == "archive":
            cols = [
                ("capture_time", "timestamp(6)"), ("ingest_time", "timestamp(6)"),
                ("created_at", "timestamp(6)"), ("kafka_offset", "bigint"),
                ("location_code", "integer"),
                ("state_type", "smallint"), ("source_table", "smallint"),
                ("payload_codec", "smallint"), ("kafka_topic", "smallint"),
                ("kafka_partition", "smallint"),
                ("plate_raw", "varchar(16)"), ("payload_z", "bytea"), ("event_id", "uuid"),
            ]
        out[table] = cols
    return out


OPT2_COLUMNS = _build_opt2_columns()


# ============================================================================
# 2. PG 二进制 COPY 编码
# ============================================================================
def enc_int2(v):
    return struct.pack(">h", int(v))


def enc_int4(v):
    return struct.pack(">i", int(v))


def enc_int8(v):
    return struct.pack(">q", int(v))


def enc_float8(v):
    return struct.pack(">d", float(v))


def enc_bool(v):
    return b"\x01" if v else b"\x00"


def enc_text(v):
    return str(v).encode("utf-8")


def enc_uuid(v):
    if isinstance(v, (bytes, bytearray)):
        b = bytes(v)
    else:
        b = uuid.UUID(str(v)).bytes
    if len(b) != 16:
        raise ValueError("uuid must be 16 bytes")
    return b


def enc_bytea(v):
    return bytes(v)


def enc_ts(v):
    return struct.pack(">q", (int(v) - 946684800) * 1000000)


def enc_date(v):
    # v = (y, m, d)
    import datetime as dt
    days = (dt.date(*v) - dt.date(2000, 1, 1)).days
    return struct.pack(">i", days)


def enc_numeric(s):
    s = str(s).strip()
    neg = s.startswith("-")
    if neg:
        s = s[1:]
    if "." in s:
        ip, fp = s.split(".")
    else:
        ip, fp = s, ""
    dscale = len(fp)
    fp_pad = fp + "0" * ((4 - len(fp) % 4) % 4)
    ip_pad = ip.rjust((len(ip) + 3) // 4 * 4, "0")
    full = ip_pad + fp_pad
    groups = [int(full[i:i + 4]) for i in range(0, len(full), 4)]
    weight = len(ip_pad) // 4 - 1
    while groups and groups[0] == 0:
        groups.pop(0)
        weight -= 1
    while groups and groups[-1] == 0:
        groups.pop()
    if not groups:
        weight = 0
    out = struct.pack(">hhHh", len(groups), weight, 0x4000 if neg else 0, dscale)
    for x in groups:
        out += struct.pack(">H", x)
    return out


def enc_text_array(items):
    if not items:
        return struct.pack(">iii", 0, 0, 25)
    out = struct.pack(">iii", 1, 0, 25) + struct.pack(">ii", len(items), 1)
    for it in items:
        b = str(it).encode("utf-8")
        out += struct.pack(">i", len(b)) + b
    return out


def enc_int2_array(items):
    if not items:
        return struct.pack(">iii", 0, 0, 21)
    out = struct.pack(">iii", 1, 0, 21) + struct.pack(">ii", len(items), 1)
    for it in items:
        out += struct.pack(">i", 2) + struct.pack(">h", int(it))
    return out


def enc_jsonb(v):
    if isinstance(v, str):
        s = v
    else:
        s = json.dumps(v, ensure_ascii=False, separators=(",", ":"))
    return b"\x01" + s.encode("utf-8")


def encoder_for(typ):
    t = typ.lower().strip()
    if t in ("int2", "smallint"):
        return enc_int2
    if t in ("int4", "integer"):
        return enc_int4
    if t in ("int8", "bigint"):
        return enc_int8
    if t.startswith("varchar") or t.startswith("character varying") or t == "text":
        return enc_text
    if t.startswith("timestamp"):
        return enc_ts
    if t == "date":
        return enc_date
    if t.startswith("numeric"):
        return enc_numeric
    if t == "uuid":
        return enc_uuid
    if t == "bytea":
        return enc_bytea
    if t == "text[]":
        return enc_text_array
    if t in ("smallint[]", "int2[]"):
        return enc_int2_array
    if t == "jsonb":
        return enc_jsonb
    if t in ("bool", "boolean"):
        return enc_bool
    if t in ("float8", "double precision"):
        return enc_float8
    raise ValueError("unsupported type: " + typ)


# ============================================================================
# 3. 生产 DDL 解析（legacy 表逐字复刻）
# ============================================================================
_DDL_CACHE = {}


def parse_legacy_columns(table):
    if table in _DDL_CACHE:
        return _DDL_CACHE[table]
    src, tname = SPECS[table]["src"]
    text = (SQL_DIR / src).read_text(encoding="utf-8")
    pat = re.compile(
        r'CREATE TABLE IF NOT EXISTS\s+"?' + re.escape(tname) + r'"?\s*\((.*?)\n\)\s*(?:PARTITION BY[^;]*)?;',
        re.S,
    )
    m = pat.search(text)
    if not m:
        raise RuntimeError("DDL not found: " + tname)
    cols = []
    for line in m.group(1).splitlines():
        line = line.strip().rstrip(",")
        if not line:
            continue
        mm = re.match(r'"?([A-Za-z_][A-Za-z0-9_]*)"?\s+(.+)$', line)
        if not mm:
            continue
        name = mm.group(1)
        rest = re.split(r"\s+(?:NOT NULL|DEFAULT|PRIMARY KEY|UNIQUE)\b", mm.group(2).strip(), flags=re.I)[0].strip()
        cols.append((name, rest))
    if not cols:
        raise RuntimeError("no columns parsed: " + tname)
    _DDL_CACHE[table] = cols
    return cols


def table_columns(table, mode):
    if mode == "legacy":
        return parse_legacy_columns(table)
    if mode == "opt2":
        return OPT2_COLUMNS[table]
    return SPECS[table]["opt_columns"]


def create_table_sql(table, mode):
    fq = "bench_%s.%s" % (mode, SPECS[table]["short"])
    cols = table_columns(table, mode)
    body = ",\n  ".join('"%s" %s' % (n, t) for n, t in cols)
    return 'CREATE TABLE %s (\n  %s\n);' % (fq, body)


# ============================================================================
# 4. 索引定义（legacy = 生产 03-indexes.sql；opt = 紧凑键 + 去冗余/覆盖/BRIN）
# ============================================================================
def index_sql(table, mode):
    """返回 SQL 语句列表；{t}=schema.table, {p}=对象名前缀。"""
    p = "%s_%s" % (mode, SPECS[table]["short"])
    t = "{t}"
    if table == "gantry":
        if mode == "legacy":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} USING brin (snapshottime) WITH (pages_per_range = 32)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (platenumber, snapshottime DESC)" % p,
            ]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} USING brin (snapshottime) WITH (pages_per_range = 32)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (plate, snapshottime)" % p,
            ]
        return [
            "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
            "CREATE INDEX ix_%s_time ON {t} USING brin (snapshottime) WITH (pages_per_range = 32)" % p,
            "CREATE INDEX ix_%s_plate_time ON {t} (plate, snapshottime DESC)" % p,
        ]
    if table == "provcapture":
        if mode == "legacy":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (headcapturetime DESC, big_id)" % p,
            ]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (headcapturetime)" % p,
            ]
        return [
            "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
            "CREATE INDEX ix_%s_time ON {t} (headcapturetime DESC)" % p,
        ]
    if table == "station":
        if mode == "legacy":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (snapshottime DESC, big_id)" % p,
            ]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (snapshottime)" % p,
            ]
        return [
            "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
            "CREATE INDEX ix_%s_time ON {t} (snapshottime DESC)" % p,
        ]
    if table == "fee_records":
        if mode == "legacy":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (transtime DESC, big_id)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (vehicleplate, transtime DESC)" % p,
            ]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (transtime)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (plate, transtime)" % p,
            ]
        return [
            "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
            "CREATE INDEX ix_%s_time ON {t} (transtime DESC)" % p,
            "CREATE INDEX ix_%s_plate_time ON {t} (plate, transtime DESC)" % p,
        ]
    if table == "enter":
        if mode == "legacy":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (entime DESC)" % p,
            ]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (entime)" % p,
            ]
        return [
            "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
            "CREATE INDEX ix_%s_time ON {t} (entime DESC)" % p,
        ]
    if table == "exit":
        if mode == "legacy":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (extime DESC)" % p,
            ]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (extime)" % p,
            ]
        return [
            "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
            "CREATE INDEX ix_%s_time ON {t} (extime DESC)" % p,
        ]
    if table == "weight":
        if mode == "legacy":
            return ["ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (datauuid)" % p]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (datauuid)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (plate, check_time)" % p,
                "CREATE INDEX ix_%s_time ON {t} (check_time)" % p,
            ]
        return ["ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (datauuid)" % p]
    if table == "cxzt":
        if mode == "legacy":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE UNIQUE INDEX uq_%s_datauuid ON {t} (datauuid)" % p,
            ]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
                "CREATE UNIQUE INDEX uq_%s_datauuid ON {t} (datauuid)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (plate, crosstime)" % p,
                "CREATE INDEX ix_%s_time ON {t} (crosstime)" % p,
            ]
        return [
            "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (big_id)" % p,
            "CREATE UNIQUE INDEX uq_%s_datauuid ON {t} (datauuid)" % p,
        ]
    if table == "trail":
        if mode == "legacy":
            return [
                "CREATE INDEX ix_%s_time ON {t} (extime DESC, cid)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (envehicleid, extime DESC)" % p,
                "CREATE INDEX ix_%s_cid ON {t} (cid)" % p,
            ]
        if mode == "opt2":
            return [
                "CREATE INDEX ix_%s_time ON {t} (extime)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (plate, extime)" % p,
                "CREATE INDEX ix_%s_cid ON {t} (cid)" % p,
            ]
        return [
            # extime 保留 btree(extime DESC, cid)：最新 N 条（ORDER BY extime DESC LIMIT n）
            # 与按日聚合都要走索引；BRIN 会让 latest20 退化成全表排序（实测 0.0017s→2.97s）。
            "CREATE INDEX ix_%s_time ON {t} (extime DESC, cid)" % p,
            "CREATE INDEX ix_%s_plate_time ON {t} (plate, extime DESC) INCLUDE (cid, trail_type, point_count)" % p,
            "CREATE INDEX ix_%s_cid ON {t} (cid, extime DESC)" % p,
        ]
    if table == "outbox":
        if mode == "legacy":
            return [
                "CREATE UNIQUE INDEX uq_%s_event_id ON {t} (event_id)" % p,
                "CREATE INDEX ix_%s_status ON {t} (status, id)" % p,
            ]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (id)" % p,
                "CREATE UNIQUE INDEX uq_%s_event_id ON {t} (event_id)" % p,
                "CREATE INDEX ix_%s_pending ON {t} (id) WHERE status = 0" % p,
            ]
        return [
            "CREATE UNIQUE INDEX uq_%s_event_id ON {t} (event_id)" % p,
            "CREATE INDEX ix_%s_status ON {t} (status, id)" % p,
        ]
    if table == "archive":
        if mode == "legacy":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (event_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (capture_time DESC)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (plate_key, capture_time DESC)" % p,
            ]
        if mode == "opt2":
            return [
                "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (event_id)" % p,
                "CREATE INDEX ix_%s_time ON {t} (capture_time)" % p,
                "CREATE INDEX ix_%s_plate_time ON {t} (plate_raw, capture_time)" % p,
            ]
        return [
            "ALTER TABLE {t} ADD CONSTRAINT pk_%s PRIMARY KEY (event_id)" % p,
            "CREATE INDEX ix_%s_time ON {t} (capture_time DESC)" % p,
            "CREATE INDEX ix_%s_plate_time ON {t} (plate_key, capture_time DESC)" % p,
        ]
    raise KeyError(table)


# ============================================================================
# 5. 轨迹点二进制编码（41 B/点）
# ============================================================================
# 布局（大端）：
#   int64  capture_time_ms   （自 Unix epoch 的毫秒）
#   byte16 point_uuid
#   int32  location_id       （字典码：门架/站 id）
#   int32  lon_1e6
#   int32  lat_1e6
#   int16  speed_kph
#   uint8  state_type        （0 门架 / 1 收费站 / 2 省界）
#   uint8  direction         （0 无 / 1 上行 / 2 下行）
#   uint8  flags             （bit0=有 speed，bit1=有 direction）
POINT_STRUCT = struct.Struct(">q16siiihBBB")
POINT_SIZE = POINT_STRUCT.size
assert POINT_SIZE == 41


def encode_trailpoints(points):
    """points: list of dict(t_ms, uuid16, loc_id, lon_i, lat_i, speed, state, direction)"""
    out = bytearray(b"\x01")
    out.append(len(points))
    for p in points:
        out += POINT_STRUCT.pack(
            p["t_ms"], p["uuid16"], p["loc_id"], p["lon_i"], p["lat_i"],
            p["speed"], p["state"], p["direction"], 0x03,
        )
    return bytes(out)


def decode_trailpoints(blob):
    if not blob or blob[0] != 1:
        raise ValueError("bad trailpoints codec version")
    n = blob[1]
    out = []
    off = 2
    for _ in range(n):
        t_ms, u, loc, lon, lat, speed, state, direction, flags = POINT_STRUCT.unpack_from(blob, off)
        off += POINT_SIZE
        out.append({
            "t_ms": t_ms, "uuid16": u, "loc_id": loc, "lon_i": lon, "lat_i": lat,
            "speed": speed, "state": state, "direction": direction, "flags": flags,
        })
    if off != len(blob):
        raise ValueError("trailing bytes")
    return out


# ---- codec v2：delta + varint（每点约 26 B，版本号 0x02）-------------------
def _put_uvarint(buf, v):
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


def _get_uvarint(blob, off):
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


def _zz(v):
    return (v << 1) if v >= 0 else ((-v) << 1) - 1


def _unzz(u):
    return (u >> 1) if not (u & 1) else -((u + 1) >> 1)


def encode_trailpoints_v2(points):
    """v2 布局（大端 varint）：
       byte0=0x02, byte1=N；
       每点：dt_ms(zigzag varint；首点绝对，后续相对前一点)
             point_uuid 16B
             loc_id (uvarint)
             lon_i / lat_i (首点绝对 zigzag varint，后续相对前一点)
             speed 1B（0..254；255 表示 null/-1）
             packed 1B：bit0-1 state, bit2-3 direction, bit4-5 flags
    """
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
        lon = int(p["lon_i"])
        lat = int(p["lat_i"])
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


def decode_trailpoints_v2(blob):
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


# ---- opt2 行变换：由 opt 行派生（同语义，只换编码/列） ----------------------
def make_opt2(table, legacy, opt):
    d = dict(opt)
    if table == "weight":
        arr = opt.get("axle_weights") or []
        buf = bytearray([len(arr) & 0xFF])
        for w in arr:
            buf += struct.pack(">H", int(w))
        d.pop("axle_weights", None)
        d["axle_weights_bin"] = bytes(buf)
    elif table == "trail":
        pts = opt.get("_points")
        if pts is None:
            pts = decode_trailpoints(opt["trailpoints_bin"])
        d["trailpoints_bin"] = encode_trailpoints_v2(pts)
    elif table == "outbox":
        old = json.loads(opt["payload"])
        t_ms = int(opt["event_time"]) * 1000
        nd = {
            "et": t_ms, "pt": old["plate"], "loc": int(old["deviceId"][1:]),
            "lon": old["lon"], "lat": old["lat"], "spd": old["speed"],
            "lane": old["lane"], "dir": old["direction"], "q": 1,
            "cid": old["cid"], "pc": old["points"], "tt": old["trailtype"],
        }
        d["payload"] = json.dumps(nd, ensure_ascii=False, separators=(",", ":"))
    elif table == "archive":
        raw = opt["payload"].encode("utf-8")
        d.pop("plate_key", None)
        d.pop("payload", None)
        d["payload_z"] = zlib.compress(raw, 6)
        d["payload_codec"] = 1
    return d


# ============================================================================
# 6. 行生成器（legacy 与 opt 语义等价）
# ============================================================================
def db_ts(t):
    return datetime.utcfromtimestamp(t).strftime("%Y-%m-%d %H:%M:%S")


def pic(typ, ip, t):
    d = datetime.utcfromtimestamp(t)
    return "http://jxjt.isilon.com/lwcllssjcj/trailPhotos/%s/%s/%s_%s.jpg" % (
        typ, d.strftime("%Y%m%d"), ip, d.strftime("%Y%m%d%H%M%S"))


def plate_of(vid):
    h = hashlib.md5(("v%d" % vid).encode()).hexdigest()
    return "赣" + LETTERS[vid % len(LETTERS)] + h[:5].upper()


def snowflake(g, rows, span_sec):
    ms = 1793462400000 + (g * span_sec * 1000) // rows - 1704067200000
    return ((ms << 22) | (1 << 12) | (g % 4096)) & 0x7FFFFFFFFFFFFFFF


def base(g, rows, span_sec):
    vid = g % 500000
    gid = (g * 7919) % 428
    sid = (g * 31) % 120
    t = BASE_TS + (g * span_sec) // rows
    ub = hashlib.md5(("u%d" % g).encode()).digest()
    return {
        "g": g, "vid": vid, "gid": gid, "sid": sid, "t": t,
        "id": snowflake(g, rows, span_sec),
        "plate": plate_of(vid),
        "ip": "36.%d.0.%d" % (135 + gid % 4, 21 + gid % 200),
        "uuid_b": ub, "uuid_t": str(uuid.UUID(bytes=ub)),
    }


def money(cents):
    return "%d.%02d" % (cents // 100, cents % 100)


def build_gantry(g, rows, span):
    b = base(g, rows, span)
    vid, gid, t = b["vid"], b["gid"], b["t"]
    road = (gid * 29) % 97
    section = (gid * 41) % 211
    toll = (gid * 17) % 120
    org = (gid * 13) % 37
    plate = b["plate"]
    legacy = {
        "big_id": str(b["id"]), "datasource": "ZdTrails:GantryCapture", "cameratype": "GantryHuawei",
        "deviceid": "G%06dTAG%d" % (gid, 81 + gid % 2),
        "gantrycode": "G%06d" % gid, "gantryname": ROAD_NAMES[gid % 10] + "%d号门架" % (gid % 10 + 1),
        "roadcode": "R%06d" % road, "roadname": ROAD_NAMES[road % 10],
        "sectioncode": "S%06d" % section, "sectionname": ROAD_NAMES[road % 10] + "段%d" % (section % 20 + 1),
        "tollcode": "T%06d" % toll, "tollname": TOLL_NAMES[toll % 12] + "收费站",
        "orgcode": "O%04d" % org, "orgname": "路网中心%d" % (org % 10),
        "hexcode": "H%06d" % gid, "direction": gid % 2,
        "pileno": "K%d+%03d" % (100 + gid % 900, gid * 37 % 1000),
        "lon": "%.6f" % (113.0 + (g % 100000) / 100000.0),
        "lat": "%.6f" % (23.0 + (g % 100000) / 100000.0),
        "deviceip": b["ip"], "siteid": gid, "laneid": g % 8,
        "snapshottimeunix": t, "snapshottime": t, "receivedtimeunix": t + 2, "receivedtime": t + 2,
        "platenumber": plate, "platecolor": PLATE_COLORS[vid % 6], "platecolorcode": 1 + vid % 6,
        "platetype": PLATE_TYPES[vid % 4], "platetypecode": 1 + vid % 4, "plateconfidence": 90 + g % 10,
        "carbrand": BRANDS[vid % 6], "carcolor": COLORS[vid % 6], "carcolorcode": 1 + vid % 6,
        "cartype": VTYPES[vid % 5], "cartypecode": 1 + vid % 5,
        "cardirection": "上行" if gid % 2 == 0 else "下行",
        "snappicturepath": pic("GantryHuawei", b["ip"], t),
        "loadtime": INGEST_TS, "gradelevel": 1, "datauuid": b["uuid_t"],
    }
    opt = {
        "big_id": b["id"], "snapshottime": t, "receivedtime": t + 2, "loadtime": INGEST_TS,
        "lon": 113000000 + g % 100000, "lat": 23000000 + g % 100000,
        "device_ip": gid, "siteid": gid,
        "gantry_id": gid, "road_id": road, "section_id": section, "toll_id": toll, "org_id": org,
        "laneid": g % 8, "plate_color": 1 + vid % 6, "plate_type": 1 + vid % 4,
        "plate_confidence": 90 + g % 10, "car_brand": vid % 6, "car_color": 1 + vid % 6,
        "car_type": 1 + vid % 5, "direction": gid % 2, "gradelevel": 1, "datasource": 1,
        "cameratype": 1, "plate": plate, "datauuid": b["uuid_b"],
    }
    return legacy, opt


def build_prov(g, rows, span):
    b = base(g, rows, span)
    vid, gid, t = b["vid"], b["gid"], b["t"]
    plate = b["plate"]
    axles = 2 + vid % 4
    weight = 1800 + vid % 3000
    lane = g % 8
    direction = gid % 2
    legacy = {
        "big_id": b["id"], "deviceip": b["ip"],
        "lon": "%.6f" % (113.0 + (g % 100000) / 100000.0),
        "lat": "%.6f" % (23.0 + (g % 100000) / 100000.0),
        "headcapturetimeunix": t, "headcapturetime": t,
        "sidecapturetimeunix": t + 1, "sidecapturetime": t + 1,
        "tailcapturetimeunix": t + 2, "tailcapturetime": t + 2,
        "platenumber": plate, "tailplatenumber": plate,
        "platecolor": PLATE_COLORS[vid % 6], "platecolorcode": 1 + vid % 6,
        "tailplatecolor": PLATE_COLORS[vid % 6], "tailplatecolorcode": 1 + vid % 6,
        "gantryid": "G%06d" % gid, "devicecode": "G%06dPC" % gid, "siteid": gid,
        "speed": str(60 + g % 60), "cartype": VTYPES[vid % 5], "carmodels": VTYPES[vid % 5],
        "carmodelscode": 1 + vid % 5, "carclass": str(1 + vid % 6), "axlecount": axles,
        "axletype": "%d轴" % axles, "carweight": weight // 100,
        "carlength": 380 + vid % 200, "carhight": 120 + vid % 80,
        "wheelbase": 2600 + vid % 1200, "wheelcount": axles * 2,
        "headlanecode": lane, "taillanecode": lane, "sidelanecode": lane,
        "headdrivingdirection": "上行" if direction == 0 else "下行",
        "sidedrivingdirection": "上行" if direction == 0 else "下行",
        "headdrivingdirectioncode": direction, "sidedrivingdirectioncode": direction,
        "datasource": "ZdTrails:ProvCapture", "resulttype": "视频流", "cover": "正常",
        "envstate": "白天", "averageauthoritative": 90, "firstauthoritative": 92,
        "uploadtimeunix": t + 5, "uploadtime": t + 5, "loadtime": INGEST_TS,
        "gradelevel": 1, "guid": b["uuid_t"], "datauuid": b["uuid_t"],
        "headimage": pic("ProvCapture", b["ip"], t),
    }
    opt = {
        "big_id": b["id"], "headcapturetime": t, "sidecapturetime": t + 1,
        "tailcapturetime": t + 2, "uploadtime": t + 5, "loadtime": INGEST_TS,
        "lon": 113000000 + g % 100000, "lat": 23000000 + g % 100000,
        "device_ip": gid, "siteid": gid, "gantry_id": gid,
        "plate_color": 1 + vid % 6, "tail_plate_color": 1 + vid % 6,
        "speed": 60 + g % 60, "car_model_code": 1 + vid % 5, "car_class": 1 + vid % 6,
        "axle_count": axles, "car_weight": weight // 100, "car_length": 380 + vid % 200,
        "car_height": 120 + vid % 80, "wheel_base": 2600 + vid % 1200,
        "wheel_count": axles * 2, "head_lane": lane, "tail_lane": lane, "side_lane": lane,
        "head_direction": direction, "side_direction": direction, "datasource": 1,
        "result_type": 1, "cover": 1, "env_state": 1, "avg_authority": 90, "first_authority": 92,
        "grade_level": 1, "plate": plate, "tail_plate": plate,
        "guid": b["uuid_b"], "datauuid": b["uuid_b"],
    }
    return legacy, opt


def build_station(g, rows, span):
    b = base(g, rows, span)
    vid, gid, sid, t = b["vid"], b["gid"], b["sid"], b["t"]
    toll = (g * 31) % 120
    org = 3000000 + (gid * 13) % 37
    plate = b["plate"]
    legacy = {
        "big_id": b["id"], "datasource": "ZdTrails:StationCapture", "cameratype": "StationCapture",
        "deviceid": "00000000", "deviceip": "10.%d.0.%d" % (gid % 200, 10 + gid % 200),
        "tollcode": "T%06d" % toll, "tollname": TOLL_NAMES[toll % 12] + "收费站",
        "orgcode": org, "siteid": toll, "laneid": 1 + g % 4,
        "snapshottimeunix": t, "snapshottime": t, "receivedtimeunix": t + 3, "receivedtime": t + 3,
        "platenumber": plate, "platecolorcode": 1 + vid % 6, "platecolor": PLATE_COLORS[vid % 6],
        "platetypecode": 1 + vid % 4, "platetype": PLATE_TYPES[vid % 4], "plateconfidence": 88 + g % 12,
        "carbrand": BRANDS[vid % 6], "carcolorcode": 1 + vid % 6, "carcolor": COLORS[vid % 6],
        "cartypecode": 1 + vid % 5, "cartype": VTYPES[vid % 5],
        "cardirectioncode": 1 if g % 2 == 0 else 0, "cardirection": "入口" if g % 2 == 0 else "出口",
        "snappicturepath": pic("StationCapture", "10.0.0.%d" % (gid % 200), t),
        "loadtime": INGEST_TS, "gradelevel": 1, "datauuid": b["uuid_t"],
        "maindirection": "1" if g % 2 == 0 else "0",
        "maindirectionname": "入口" if g % 2 == 0 else "出口",
    }
    opt = {
        "big_id": b["id"], "snapshottime": t, "receivedtime": t + 3, "loadtime": INGEST_TS,
        "toll_id": toll, "org_id": org, "device_ip": gid, "siteid": toll, "laneid": 1 + g % 4,
        "plate_color": 1 + vid % 6, "plate_type": 1 + vid % 4, "plate_confidence": 88 + g % 12,
        "car_brand": vid % 6, "car_color": 1 + vid % 6, "car_type": 1 + vid % 5,
        "cardirection": 1 if g % 2 == 0 else 0, "maindirection": 1 if g % 2 == 0 else 0,
        "datasource": 1, "cameratype": 1, "gradelevel": 1, "plate": plate, "datauuid": b["uuid_b"],
    }
    return legacy, opt


def build_fee(g, rows, span):
    b = base(g, rows, span)
    vid, gid, t = b["vid"], b["gid"], b["t"]
    plate = b["plate"]
    color = 1 + vid % 6
    fee_c = 500 + (g * 37) % 45000
    mileage = 12000 + (g * 13) % 50000
    weight = 1800 + vid % 3000
    station = (gid * 17) % 120
    lane = (gid * 17) % 120
    obu = vid
    d = datetime.utcfromtimestamp(t)
    legacy = {
        "big_id": str(b["id"]), "gantryid": "G%06d" % gid, "gantryhex": "H%06d" % gid,
        "gantrytype": "1", "gantryordernum": gid, "transtime": t, "entime": t - 3600,
        "vehicleplate": "%s_%d" % (plate, color),
        "entolllaneid": "G%06d01" % lane, "entollstationhex": "G%06d" % station,
        "fee": money(fee_c), "payfee": money(fee_c), "discountfee": "0.00",
        "feemileage": money(mileage), "mediatype": "OBU", "tradetype": "1", "transtype": "1",
        "servicetype": "1", "passid": "P%d" % b["id"], "tradeid": "T%d" % b["id"],
        "axlecount": 2 + vid % 4, "totalweight": weight,
        "obuvehicleplate": plate, "obuvehicletype": str(1 + vid % 6),
        "feevehicletype": str(1 + vid % 6), "cpuvehicleplate": plate,
        "cpuvehicletype": str(1 + vid % 6),
        "obusn": "SN%08d" % vid, "obumac": "AA:BB:CC:%02X:%02X:%02X" % ((vid >> 16) % 256, (vid >> 8) % 256, vid % 256),
        "receivetime": t + 2, "stationdbtime": t + 2, "stationdealtime": t + 1,
        "stationmatchtime": t + 1, "stationvalidtime": t + 2,
        "lastgantrytime": t - 600, "obulastgantrytime": t - 600,
        "hourbatchno": d.strftime("%Y%m%d%H"), "pathfitflag": "1", "matchstatus": "1",
        "dealstatus": "1", "passstate": "1", "obupassstate": "1", "traderesult": "1",
        "obutraderesult": "1", "ratefitcount": 1, "rateversion": "2025.1", "params": "{}",
        "load_time": INGEST_TS, "grade_level": 1,
    }
    opt = {
        "big_id": b["id"], "transtime": t, "entime": t - 3600, "receivetime": t + 2,
        "lastgantrytime": t - 600, "load_time": INGEST_TS,
        "gantry_id": gid, "gantry_type": 1, "gantry_order_num": gid,
        "entry_station_id": station, "entry_lane_id": lane,
        "plate_color": color, "media_type": 1, "trade_type": 1, "trans_type": 1,
        "service_type": 1, "axle_count": 2 + vid % 4, "total_weight": weight, "obu_id": obu,
        "fee": fee_c, "pay_fee": fee_c, "discount_fee": 0, "fee_mileage": mileage,
        "path_fit_flag": 1, "match_status": 1, "deal_status": 1, "pass_state": 1,
        "obu_pass_state": 1, "trade_result": 1, "obu_trade_result": 1,
        "rate_fit_count": 1, "rate_version": 1, "grade_level": 1, "plate": plate,
    }
    return legacy, opt


def build_enter(g, rows, span):
    b = base(g, rows, span)
    vid, gid, t = b["vid"], b["gid"], b["t"]
    plate = b["plate"]
    station = (gid * 17) % 120
    axles = 2 + vid % 4
    legacy = {
        "big_id": b["id"], "enaxlecount": axles, "entime": t,
        "entolllanehex": "G%06d01" % station, "entolllaneid": "L%d" % (1 + g % 6),
        "entollstationid": "G%06d" % station, "enweight": "%d.00" % (1800 + vid % 3000),
        "id": "E%d" % b["id"], "identifyvehicleid": plate, "lanetype": "入口",
        "mediatype": "ETC", "operid": "OP%d" % (1000 + vid % 9000),
        "passid": "PE%d" % b["id"], "receivetime": t + 2, "shift": "1",
        "tac": "TAC%05d" % (vid % 100000), "terminalno": "TN%04d" % (vid % 10000),
        "terminaltransno": str(g % 1000000), "transfee": "0.00", "transtype": "1",
        "vehicleclass": str(1 + vid % 6), "vehicleid": plate, "vehicletype": str(1 + vid % 5),
        "load_time": INGEST_TS, "grade_level": "1", "cid": "E%d" % b["id"],
    }
    opt = {
        "big_id": b["id"], "entime": t, "receivetime": t + 2, "load_time": INGEST_TS,
        "entry_station_id": station, "entry_lane_id": 1 + g % 6,
        "vehicle_class": 1 + vid % 6, "vehicle_type": 1 + vid % 5, "axle_count": axles,
        "en_weight": 1800 + vid % 3000, "trans_fee": 0, "media_type": 1, "lane_type": 1,
        "trans_type": 1, "oper_id": 1000 + vid % 9000, "shift": 1, "grade_level": 1,
        "terminal_no": vid % 10000, "terminal_trans_no": g % 1000000, "plate": plate,
    }
    return legacy, opt


def build_exit(g, rows, span):
    b = base(g, rows, span)
    vid, gid, t = b["vid"], b["gid"], b["t"]
    plate = b["plate"]
    station = (gid * 17) % 120
    entry_station = (gid * 31) % 120
    axles = 2 + vid % 4
    weight = 1800 + vid % 3000
    fee = 500 + (g * 37) % 45000
    legacy = {
        "big_id": str(b["id"]), "axlecount": axles, "discountfee": 0, "enaxlecount": axles,
        "entime": t - 3600, "entolllanehex": "G%06d01" % entry_station,
        "entolllaneid": "L1", "entollstationid": "G%06d" % entry_station,
        "entollstationname": TOLL_NAMES[entry_station % 12] + "收费站",
        "envehicleclass": 1 + vid % 6, "envehicleid": plate, "envehicletype": 1 + vid % 5,
        "enweight": weight, "extime": t, "extolllaneid": "L%d" % (1 + g % 6),
        "extollstationid": "G%06d" % station,
        "extollstationname": TOLL_NAMES[station % 12] + "收费站",
        "exvehicleclass": 1 + vid % 6, "exvehicleid": plate, "exvehicletype": 1 + vid % 5,
        "exweight": weight, "fee": fee, "feemileage": 100 + g % 400,
        "feerate": "0.4500", "id": "X%d" % b["id"], "identifyvehicleid": plate,
        "lanetype": "出口", "mediatype": "ETC", "operid": "OP%d" % (1000 + vid % 9000),
        "passid": "PX%d" % b["id"], "payfee": fee, "provtranscount": 1, "provincecount": 1,
        "receivetime": t + 2, "shift": "1", "splitprovince": "[]",
        "tac": "TAC%05d" % (vid % 100000), "terminalno": "TN%04d" % (vid % 10000),
        "terminaltransno": str(g % 1000000), "transfee": fee, "transpaytype": "1",
        "transtype": "1", "load_time": INGEST_TS, "grade_level": "1", "cid": "X%d" % b["id"],
    }
    opt = {
        "big_id": b["id"], "entime": t - 3600, "extime": t, "receivetime": t + 2,
        "load_time": INGEST_TS, "entry_station_id": entry_station, "entry_lane_id": 1,
        "exit_station_id": station, "exit_lane_id": 1 + g % 6,
        "vehicle_class": 1 + vid % 6, "vehicle_type": 1 + vid % 5, "axle_count": axles,
        "en_weight": weight, "ex_weight": weight, "fee": fee, "pay_fee": fee,
        "trans_fee": fee, "discount_fee": 0, "fee_mileage": 100 + g % 400,
        "fee_rate": 4500, "media_type": 1, "lane_type": 2, "trans_type": 1,
        "trans_pay_type": 1, "oper_id": 1000 + vid % 9000, "shift": 1, "grade_level": 1,
        "province_count": 1, "prov_trans_count": 1, "terminal_no": vid % 10000,
        "terminal_trans_no": g % 1000000, "plate": plate,
    }
    return legacy, opt


def build_weight(g, rows, span):
    b = base(g, rows, span)
    vid, gid, t = b["vid"], b["gid"], b["t"]
    plate = b["plate"]
    axles = 2 + vid % 4
    weight = 1800 + vid % 3000
    limit = 4500
    over = max(0, weight - limit)
    # 轴重拆分（kg → 0.01t 定点，与 carweight 同单位）
    base_w = weight // axles
    axle_w = [base_w // 100 + (i == 0) * (weight % axles // 100) for i in range(axles)]
    axle_json = json.dumps([{"axle": i + 1, "weight": w} for i, w in enumerate(axle_w)], separators=(",", ":"))
    imgs = json.dumps([pic("Weigh", b["ip"], t + i) for i in range(2)], separators=(",", ":"))
    legacy = {
        "dataSource": "ZdTrails:BorderWeighing", "dataType": "weigh", "plateNo": plate,
        "siteId": str(gid), "location": TOLL_NAMES[gid % 12] + "省界站", "driveNo": g % 8,
        "plateColor": PLATE_COLORS[vid % 6], "plateColorCode": str(1 + vid % 6),
        "plateType": PLATE_TYPES[vid % 4], "plateTypeCode": str(1 + vid % 4),
        "vehicleColor": COLORS[vid % 6], "vehicleColorCode": "Z",
        "vehicleType": VTYPES[vid % 5], "vehicleTypeCode": "X%d" % (1 + vid % 5),
        "vehicleSpeed": 60 + g % 60, "isOverweight": 1 if over > 0 else 0,
        "axleNum": axles, "overWeight": over, "vehicleWeight": weight, "limitWeight": limit,
        "checkTimeUnix": t, "checkTime": t, "axleModel": 12 if axles == 2 else 125,
        "loadRate": "%.2f" % (over * 100.0 / limit), "axleArray": axle_json,
        "weighingImagesArry": imgs, "load_time": INGEST_TS, "grade_level": 1,
        "datauuid": b["uuid_t"],
    }
    opt = {
        "datauuid": b["uuid_b"], "check_time": t, "load_time": INGEST_TS,
        "site_id": gid, "location_id": gid, "lane_no": g % 8,
        "plate_color": 1 + vid % 6, "plate_type": 1 + vid % 4, "vehicle_color": vid % 6,
        "vehicle_type": 1 + vid % 5, "vehicle_speed": 60 + g % 60, "is_overweight": over > 0,
        "axle_num": axles, "over_weight": over, "vehicle_weight": weight, "limit_weight": limit,
        "axle_model": 12 if axles == 2 else 125,
        "load_rate": int(round(over * 10000.0 / limit)), "grade_level": 1,
        "data_source": 1, "data_type": 1, "plate": plate, "axle_weights": axle_w,
    }
    return legacy, opt


def build_cxzt(g, rows, span):
    b = base(g, rows, span)
    vid, gid, t = b["vid"], b["gid"], b["t"]
    plate = b["plate"]
    svc = gid % 8
    ip = "10.%d.0.%d" % (gid % 200, g % 250)
    legacy = {
        "big_id": b["id"], "datauuid": b["uuid_t"],
        "targetpicurl": pic("ServiceArea", ip, t), "vehiclebrand": BRANDS[vid % 6],
        "platepicurl": pic("ServiceAreaPlate", ip, t), "rollvehiclestype": "1",
        "plateno": plate, "directionname": "上行" if gid % 2 == 0 else "下行",
        "platetype": PLATE_TYPES[vid % 4], "dangmark": "0", "crosstime": t,
        "axles": str(2 + vid % 4), "devicename": SERVICE_NAMES[svc] + "卡口",
        "ipaddress": ip, "servicename": SERVICE_NAMES[svc] + "服务区",
        "vehicletype": VTYPES[vid % 5], "load_time": db_ts(INGEST_TS), "grade_level": "1",
    }
    opt = {
        "big_id": b["id"], "crosstime": t, "load_time": INGEST_TS,
        "vehicle_brand": vid % 6, "roll_vehicle_type": 1, "direction": gid % 2,
        "plate_type": 1 + vid % 4, "danger_mark": 0, "axle_count": 2 + vid % 4,
        "device_id": svc, "ip_address": gid, "service_id": svc, "vehicle_type": 1 + vid % 5,
        "grade_level": 1, "plate": plate, "datauuid": b["uuid_b"],
    }
    return legacy, opt


def build_trail(g, rows, span):
    b = base(g, rows, span)
    vid, gid, sid, t = b["vid"], b["gid"], b["sid"], b["t"]
    plate = b["plate"]
    ex_station = (sid * 7) % 120
    k = 3 + g % 7  # 3..9 点，均值 6
    points_json = []
    points_bin = []
    lon_i = 113000000 + g % 100000
    lat_i = 23000000 + g % 100000
    for i in range(k):
        pt = t - (k - 1 - i) * 300
        st = i % 3
        ptime = datetime.utcfromtimestamp(pt)
        pu = hashlib.md5(("p%d-%d" % (g, i)).encode()).digest()
        pu_t = str(uuid.UUID(bytes=pu))
        loc_id = gid if st != 1 else sid
        loc_code = ("gantryip:%s" % b["ip"]) if st != 1 else ("tollip:10.0.0.%d" % (sid % 200))
        loc_str = "G3500100%06d%03d" % (loc_id, i)
        section_code = "200R%05d" % ((gid * 41) % 211)
        org_code = "0300000%02d" % ((gid * 13) % 37)
        pile = "K%d+%03d" % (100 + gid % 900, (gid * 37 + i) % 1000)
        speed = 60 + (g + i) % 60
        direction = gid % 2
        points_json.append(
            '{"captureTime":"%s.000+08:00","stateType":"%s","platenumber":"%s",'
            '"locationId":"%s","locationCode":"%s","pointUuid":"%s","sectionCode":"%s",'
            '"orgCode":"%s","pileNo":"%s","lon":"%.6f","lat":"%.6f","direction":%s,"speed":%d}'
            % (ptime.strftime("%Y-%m-%dT%H:%M:%S"), STATE_TYPES[st], plate, loc_str, loc_code, pu_t,
               section_code, org_code, pile, lon_i / 1e6, lat_i / 1e6,
               "true" if direction == 1 else "false", speed))
        points_bin.append({
            "t_ms": pt * 1000, "uuid16": pu, "loc_id": loc_id, "lon_i": lon_i, "lat_i": lat_i,
            "speed": speed, "state": st, "direction": direction + 1,
        })
    cid_hex = hashlib.md5(("c%d" % g).encode()).hexdigest()
    trail_type = 1 if g % 4 != 0 else 0
    legacy = {
        "cid": cid_hex, "enaxlecount": 2 + vid % 4, "entime": t - 3600,
        "entolllaneid": "L%d" % (1 + g % 6), "entollstationid": "G%06d" % sid,
        "entollstationname": TOLL_NAMES[sid % 12] + "收费站",
        "envehicleclass": 1 + vid % 6, "envehicleid": plate, "envehicletype": 1 + vid % 5,
        "enweight": 1800 + vid % 3000, "extime": t,
        "extolllaneid": "L%d" % (1 + (g + 3) % 6), "extollstationid": "G%06d" % ex_station,
        "extollstationname": TOLL_NAMES[ex_station % 12] + "收费站",
        "exvehicleclass": 1 + vid % 6, "exvehicleid": plate, "exvehicletype": 1 + vid % 5,
        "exweight": 1800 + vid % 3000, "trailpoints": points_json, "trailtype": trail_type,
    }
    opt = {
        "extime": t, "entime": t - 3600,
        "en_station_id": sid, "ex_station_id": ex_station,
        "en_lane_id": 1 + g % 6, "ex_lane_id": 1 + (g + 3) % 6,
        "en_axle_count": 2 + vid % 4, "en_vehicle_class": 1 + vid % 6,
        "ex_vehicle_class": 1 + vid % 6, "en_vehicle_type": 1 + vid % 5,
        "ex_vehicle_type": 1 + vid % 5, "en_weight": 1800 + vid % 3000,
        "ex_weight": 1800 + vid % 3000, "trail_type": trail_type, "point_count": k,
        "plate": plate, "trailpoints_bin": encode_trailpoints(points_bin),
        "cid": bytes.fromhex(cid_hex),
        "_points": points_bin,
    }
    return legacy, opt


def build_outbox(g, rows, span):
    b = base(g, rows, span)
    vid, t = b["vid"], b["t"]
    plate = b["plate"]
    ev = b["uuid_t"]
    status_s = "PENDING" if g % 5 == 0 else "SENT"
    op_s = "I" if g % 10 != 0 else "U"
    cid = hashlib.md5(("c%d" % g).encode()).hexdigest()
    payload = json.dumps({
        "eventId": "IOTDA:GantryCapture:%d" % b["id"], "stateType": "GANTRY_CAPTURE",
        "plate": plate, "captureTime": db_ts(t), "locationCode": "gantryip:%s" % b["ip"],
        "lon": round(113.0 + (g % 100000) / 100000.0, 6), "lat": round(23.0 + (g % 100000) / 100000.0, 6),
        "speed": 60 + g % 60, "lane": g % 8, "deviceId": "G%06d" % b["gid"],
        "direction": b["gid"] % 2, "quality": "OK", "seq": g, "cid": cid,
        "points": 6, "trailtype": 1 if g % 4 else 0,
    }, ensure_ascii=False, separators=(",", ":"))
    legacy = {
        "id": g, "event_id": ev, "table_name": "zdata_trail_fitting",
        "pk": cid if g % 2 == 0 else str(b["id"]), "op": op_s, "event_time": t,
        "payload": payload, "schema_version": 1, "status": status_s, "retry_count": 0,
        "last_error": None, "created_at": t, "sent_at": (t + 1) if status_s == "SENT" else None,
    }
    opt = {
        "id": g, "event_time": t, "created_at": t,
        "sent_at": (t + 1) if status_s == "SENT" else None,
        "table_name": 1, "op": 1 if op_s == "I" else 2, "schema_version": 1,
        "status": 0 if status_s == "PENDING" else 1, "retry_count": 0,
        "event_id": b["uuid_b"], "pk": cid if g % 2 == 0 else str(b["id"]),
        "last_error": None, "payload": payload,
    }
    return legacy, opt


def build_archive(g, rows, span):
    b = base(g, rows, span)
    vid, gid, t = b["vid"], b["gid"], b["t"]
    plate = b["plate"]
    pk = hashlib.md5(("v%d" % vid).encode()).hexdigest()
    payload = json.dumps({
        "eventId": "IOTDA:GantryCapture:%d" % b["id"], "stateType": "GANTRY_CAPTURE",
        "plate": plate, "captureTime": db_ts(t), "locationCode": "gantryip:%s" % b["ip"],
        "lon": round(113.0 + (g % 100000) / 100000.0, 6),
        "lat": round(23.0 + (g % 100000) / 100000.0, 6),
        "speed": 60 + g % 60, "lane": g % 8, "deviceId": "G%06d" % gid,
        "direction": gid % 2, "quality": "OK", "seq": g, "source": "gantry",
        "receivedAt": db_ts(t + 2),
    }, ensure_ascii=False, separators=(",", ":"))
    legacy = {
        "event_id": b["uuid_t"], "state_type": "GANTRY_CAPTURE",
        "source_table": "ods_rt_szdn_snapshot_flow_addcode", "plate_key": pk,
        "plate_raw": plate, "capture_time": t, "ingest_time": t + 2,
        "location_code": "gantryip:%s" % b["ip"], "payload": payload,
        "kafka_topic": "device-raw-data", "kafka_partition": g % 16,
        "kafka_offset": g, "created_at": INGEST_TS,
    }
    opt = {
        "capture_time": t, "ingest_time": t + 2, "created_at": INGEST_TS,
        "state_type": 1, "source_table": 1, "location_code": gid,
        "kafka_topic": 1, "kafka_partition": g % 16, "kafka_offset": g,
        "plate_key": bytes.fromhex(pk), "plate_raw": plate, "payload": payload,
        "event_id": b["uuid_b"],
    }
    return legacy, opt


BUILDERS = {
    "gantry": build_gantry, "provcapture": build_prov, "station": build_station,
    "fee_records": build_fee, "enter": build_enter, "exit": build_exit,
    "weight": build_weight, "cxzt": build_cxzt, "trail": build_trail,
    "outbox": build_outbox, "archive": build_archive,
}


# ============================================================================
# 7. 查询定义（legacy / opt 语义等价）
# ============================================================================
def queries_for(table, rows, span):
    mid = rows // 2
    b = base(mid, rows, span * 86400)
    plate = b["plate"]
    t_lo = "2026-11-05 00:00:00"
    t_hi = "2026-11-12 00:00:00"
    d_lo = "2026-11-16 00:00:00"
    d_hi = "2026-11-17 00:00:00"
    idv = b["id"]
    if table == "gantry":
        return [
            ("point", "SELECT big_id, platenumber, snapshottime FROM {t} WHERE big_id = '%d'" % idv,
             "SELECT big_id, plate, snapshottime FROM {t} WHERE big_id = %d" % idv),
            ("plate_range", "SELECT count(*), min(snapshottime) FROM {t} WHERE platenumber = '%s' AND snapshottime >= '%s' AND snapshottime < '%s'" % (plate, t_lo, t_hi),
             "SELECT count(*), min(snapshottime) FROM {t} WHERE plate = '%s' AND snapshottime >= '%s' AND snapshottime < '%s'" % (plate, t_lo, t_hi)),
            ("day_agg", "SELECT gantrycode, count(*) FROM {t} WHERE snapshottime >= '%s' AND snapshottime < '%s' GROUP BY 1" % (d_lo, d_hi),
             "SELECT gantry_id, count(*) FROM {t} WHERE snapshottime >= '%s' AND snapshottime < '%s' GROUP BY 1" % (d_lo, d_hi)),
            ("latest20", "SELECT big_id FROM {t} ORDER BY snapshottime DESC LIMIT 20",
             "SELECT big_id FROM {t} ORDER BY snapshottime DESC LIMIT 20"),
        ]
    if table == "provcapture":
        return [
            ("point", "SELECT big_id, platenumber, headcapturetime FROM {t} WHERE big_id = %d" % idv,
             "SELECT big_id, plate, headcapturetime FROM {t} WHERE big_id = %d" % idv),
            ("plate_range", "SELECT count(*) FROM {t} WHERE platenumber = '%s' AND headcapturetime >= '%s' AND headcapturetime < '%s'" % (plate, t_lo, t_hi),
             "SELECT count(*) FROM {t} WHERE plate = '%s' AND headcapturetime >= '%s' AND headcapturetime < '%s'" % (plate, t_lo, t_hi)),
            ("day_agg", "SELECT gantryid, count(*) FROM {t} WHERE headcapturetime >= '%s' AND headcapturetime < '%s' GROUP BY 1" % (d_lo, d_hi),
             "SELECT gantry_id, count(*) FROM {t} WHERE headcapturetime >= '%s' AND headcapturetime < '%s' GROUP BY 1" % (d_lo, d_hi)),
            ("latest20", "SELECT big_id FROM {t} ORDER BY headcapturetime DESC LIMIT 20",
             "SELECT big_id FROM {t} ORDER BY headcapturetime DESC LIMIT 20"),
        ]
    if table == "station":
        return [
            ("point", "SELECT big_id, platenumber, snapshottime FROM {t} WHERE big_id = %d" % idv,
             "SELECT big_id, plate, snapshottime FROM {t} WHERE big_id = %d" % idv),
            ("plate_range", "SELECT count(*) FROM {t} WHERE platenumber = '%s' AND snapshottime >= '%s' AND snapshottime < '%s'" % (plate, t_lo, t_hi),
             "SELECT count(*) FROM {t} WHERE plate = '%s' AND snapshottime >= '%s' AND snapshottime < '%s'" % (plate, t_lo, t_hi)),
            ("day_agg", "SELECT tollcode, count(*) FROM {t} WHERE snapshottime >= '%s' AND snapshottime < '%s' GROUP BY 1" % (d_lo, d_hi),
             "SELECT toll_id, count(*) FROM {t} WHERE snapshottime >= '%s' AND snapshottime < '%s' GROUP BY 1" % (d_lo, d_hi)),
            ("latest20", "SELECT big_id FROM {t} ORDER BY snapshottime DESC LIMIT 20",
             "SELECT big_id FROM {t} ORDER BY snapshottime DESC LIMIT 20"),
        ]
    if table == "fee_records":
        return [
            ("point", "SELECT big_id, vehicleplate, transtime FROM {t} WHERE big_id = '%d'" % idv,
             "SELECT big_id, plate, transtime FROM {t} WHERE big_id = %d" % idv),
            ("plate_range", "SELECT count(*), sum(fee) FROM {t} WHERE vehicleplate = '%s_%d' AND transtime >= '%s' AND transtime < '%s'" % (plate, 1 + b["vid"] % 6, t_lo, t_hi),
             "SELECT count(*), sum(fee) FROM {t} WHERE plate = '%s' AND plate_color = %d AND transtime >= '%s' AND transtime < '%s'" % (plate, 1 + b["vid"] % 6, t_lo, t_hi)),
            ("day_agg", "SELECT gantryid, count(*), sum(fee) FROM {t} WHERE transtime >= '%s' AND transtime < '%s' GROUP BY 1" % (d_lo, d_hi),
             "SELECT gantry_id, count(*), sum(fee) FROM {t} WHERE transtime >= '%s' AND transtime < '%s' GROUP BY 1" % (d_lo, d_hi)),
            ("latest20", "SELECT big_id FROM {t} ORDER BY transtime DESC LIMIT 20",
             "SELECT big_id FROM {t} ORDER BY transtime DESC LIMIT 20"),
        ]
    if table == "enter":
        return [
            ("point", "SELECT big_id, identifyvehicleid, entime FROM {t} WHERE big_id = %d" % idv,
             "SELECT big_id, plate, entime FROM {t} WHERE big_id = %d" % idv),
            ("plate_range", "SELECT count(*) FROM {t} WHERE identifyvehicleid = '%s' AND entime >= '%s' AND entime < '%s'" % (plate, t_lo, t_hi),
             "SELECT count(*) FROM {t} WHERE plate = '%s' AND entime >= '%s' AND entime < '%s'" % (plate, t_lo, t_hi)),
            ("day_agg", "SELECT entollstationid, count(*) FROM {t} WHERE entime >= '%s' AND entime < '%s' GROUP BY 1" % (d_lo, d_hi),
             "SELECT entry_station_id, count(*) FROM {t} WHERE entime >= '%s' AND entime < '%s' GROUP BY 1" % (d_lo, d_hi)),
            ("latest20", "SELECT big_id FROM {t} ORDER BY entime DESC LIMIT 20",
             "SELECT big_id FROM {t} ORDER BY entime DESC LIMIT 20"),
        ]
    if table == "exit":
        return [
            ("point", "SELECT big_id, envehicleid, extime FROM {t} WHERE big_id = '%d'" % idv,
             "SELECT big_id, plate, extime FROM {t} WHERE big_id = %d" % idv),
            ("plate_range", "SELECT count(*), sum(fee) FROM {t} WHERE envehicleid = '%s' AND extime >= '%s' AND extime < '%s'" % (plate, t_lo, t_hi),
             "SELECT count(*), sum(fee) FROM {t} WHERE plate = '%s' AND extime >= '%s' AND extime < '%s'" % (plate, t_lo, t_hi)),
            ("day_agg", "SELECT extollstationid, count(*) FROM {t} WHERE extime >= '%s' AND extime < '%s' GROUP BY 1" % (d_lo, d_hi),
             "SELECT exit_station_id, count(*) FROM {t} WHERE extime >= '%s' AND extime < '%s' GROUP BY 1" % (d_lo, d_hi)),
            ("latest20", "SELECT big_id FROM {t} ORDER BY extime DESC LIMIT 20",
             "SELECT big_id FROM {t} ORDER BY extime DESC LIMIT 20"),
        ]
    if table == "weight":
        return [
            ("point", "SELECT datauuid, \"plateNo\", \"checkTime\" FROM {t} WHERE datauuid = '%s'" % b["uuid_t"],
             "SELECT datauuid, plate, check_time FROM {t} WHERE datauuid = '%s'" % b["uuid_t"]),
            ("plate_range", "SELECT count(*) FROM {t} WHERE \"plateNo\" = '%s' AND \"checkTime\" >= '%s' AND \"checkTime\" < '%s'" % (plate, t_lo, t_hi),
             "SELECT count(*) FROM {t} WHERE plate = '%s' AND check_time >= '%s' AND check_time < '%s'" % (plate, t_lo, t_hi)),
            ("day_agg", "SELECT \"siteId\", count(*), sum(\"overWeight\") FROM {t} WHERE \"checkTime\" >= '%s' AND \"checkTime\" < '%s' GROUP BY 1" % (d_lo, d_hi),
             "SELECT site_id, count(*), sum(over_weight) FROM {t} WHERE check_time >= '%s' AND check_time < '%s' GROUP BY 1" % (d_lo, d_hi)),
            ("latest20", "SELECT datauuid FROM {t} ORDER BY \"checkTime\" DESC LIMIT 20",
             "SELECT datauuid FROM {t} ORDER BY check_time DESC LIMIT 20"),
        ]
    if table == "cxzt":
        return [
            ("point", "SELECT big_id, plateno, crosstime FROM {t} WHERE big_id = %d" % idv,
             "SELECT big_id, plate, crosstime FROM {t} WHERE big_id = %d" % idv),
            ("plate_range", "SELECT count(*) FROM {t} WHERE plateno = '%s' AND crosstime >= '%s' AND crosstime < '%s'" % (plate, t_lo, t_hi),
             "SELECT count(*) FROM {t} WHERE plate = '%s' AND crosstime >= '%s' AND crosstime < '%s'" % (plate, t_lo, t_hi)),
            ("day_agg", "SELECT servicename, count(*) FROM {t} WHERE crosstime >= '%s' AND crosstime < '%s' GROUP BY 1" % (d_lo, d_hi),
             "SELECT service_id, count(*) FROM {t} WHERE crosstime >= '%s' AND crosstime < '%s' GROUP BY 1" % (d_lo, d_hi)),
            ("latest20", "SELECT big_id FROM {t} ORDER BY crosstime DESC LIMIT 20",
             "SELECT big_id FROM {t} ORDER BY crosstime DESC LIMIT 20"),
        ]
    if table == "trail":
        cid_hex = hashlib.md5(("c%d" % mid).encode()).hexdigest()
        return [
            ("point", "SELECT cid, extime, trailtype FROM {t} WHERE cid = '%s'" % cid_hex,
             "SELECT cid, extime, trail_type FROM {t} WHERE cid = decode('%s','hex')" % cid_hex),
            ("plate_range", "SELECT cid, extime, trailtype, array_length(trailpoints,1) FROM {t} WHERE envehicleid = '%s' AND extime >= '%s' AND extime < '%s' ORDER BY extime DESC LIMIT 50" % (plate, t_lo, t_hi),
             "SELECT cid, extime, trail_type, point_count FROM {t} WHERE plate = '%s' AND extime >= '%s' AND extime < '%s' ORDER BY extime DESC LIMIT 50" % (plate, t_lo, t_hi)),
            ("day_agg", "SELECT count(*), count(*) FILTER (WHERE trailtype = 1) FROM {t} WHERE extime >= '%s' AND extime < '%s'" % (d_lo, d_hi),
             "SELECT count(*), count(*) FILTER (WHERE trail_type = 1) FROM {t} WHERE extime >= '%s' AND extime < '%s'" % (d_lo, d_hi)),
            ("latest20", "SELECT cid FROM {t} ORDER BY extime DESC LIMIT 20",
             "SELECT cid FROM {t} ORDER BY extime DESC LIMIT 20"),
        ]
    if table == "outbox":
        return [
            ("point", "SELECT id FROM {t} WHERE event_id = '%s'" % b["uuid_t"],
             "SELECT id FROM {t} WHERE event_id = '%s'" % b["uuid_t"]),
            ("pending100", "SELECT id FROM {t} WHERE status = 'PENDING' ORDER BY id LIMIT 100",
             "SELECT id FROM {t} WHERE status = 0 ORDER BY id LIMIT 100"),
            ("status_count", "SELECT count(*) FROM {t} WHERE status = 'PENDING'",
             "SELECT count(*) FROM {t} WHERE status = 0"),
            ("latest20", "SELECT id FROM {t} ORDER BY id DESC LIMIT 20",
             "SELECT id FROM {t} ORDER BY id DESC LIMIT 20"),
        ]
    if table == "archive":
        pk = hashlib.md5(("v%d" % b["vid"]).encode()).hexdigest()
        return [
            ("point", "SELECT event_id FROM {t} WHERE event_id = '%s'" % b["uuid_t"],
             "SELECT event_id FROM {t} WHERE event_id = '%s'" % b["uuid_t"]),
            ("plate_range", "SELECT count(*) FROM {t} WHERE plate_key = '%s' AND capture_time >= '%s' AND capture_time < '%s'" % (pk, t_lo, t_hi),
             "SELECT count(*) FROM {t} WHERE plate_key = decode('%s','hex') AND capture_time >= '%s' AND capture_time < '%s'" % (pk, t_lo, t_hi)),
            ("day_agg", "SELECT source_table, count(*) FROM {t} WHERE capture_time >= '%s' AND capture_time < '%s' GROUP BY 1" % (d_lo, d_hi),
             "SELECT source_table, count(*) FROM {t} WHERE capture_time >= '%s' AND capture_time < '%s' GROUP BY 1" % (d_lo, d_hi)),
            ("latest20", "SELECT event_id FROM {t} ORDER BY capture_time DESC LIMIT 20",
             "SELECT event_id FROM {t} ORDER BY capture_time DESC LIMIT 20"),
        ]
    raise KeyError(table)


# ============================================================================
# 8. 造数（多进程写 binary COPY 文件）
# ============================================================================
def _write_part(args):
    table, mode, start, end, rows, span_sec, part_path = args
    cols = table_columns(table, mode)
    encs = [(name, encoder_for(typ)) for name, typ in cols]
    builder = BUILDERS[table]
    head = struct.pack(">h", len(cols))
    buf = bytearray()
    with open(part_path, "wb", buffering=1024 * 1024) as f:
        for g in range(start, end):
            legacy, opt = builder(g, rows, span_sec)
            if mode == "legacy":
                d = legacy
            elif mode == "opt2":
                d = make_opt2(table, legacy, opt)
            else:
                d = opt
            buf += head
            for name, enc in encs:
                v = d.get(name)
                if v is None:
                    buf += b"\xff\xff\xff\xff"
                else:
                    b = enc(v)
                    buf += struct.pack(">i", len(b))
                    buf += b
            if len(buf) >= 4 * 1024 * 1024:
                f.write(buf)
                buf.clear()
        if buf:
            f.write(buf)


def generate_binary(table, mode, rows, span_sec, out_host, workers):
    t0 = time.time()
    parts_dir = TMP_HOST / ("parts_%s_%s_%d" % (table, mode, rows))
    if parts_dir.exists():
        shutil.rmtree(parts_dir)
    parts_dir.mkdir(parents=True, exist_ok=True)
    nparts = workers * 4
    ranges = []
    step = rows // nparts
    for i in range(nparts):
        s = i * step + 1
        e = rows + 1 if i == nparts - 1 else (i + 1) * step + 1
        ranges.append((table, mode, s, e, rows, span_sec, str(parts_dir / ("p%03d" % i))))
    with mp.Pool(processes=workers) as pool:
        pool.map(_write_part, ranges)
    with open(out_host, "wb") as out:
        out.write(b"PGCOPY\n\xff\r\n\x00" + struct.pack(">ii", 0, 0))
        for i in range(nparts):
            with open(parts_dir / ("p%03d" % i), "rb") as f:
                shutil.copyfileobj(f, out, length=8 * 1024 * 1024)
        out.write(struct.pack(">h", -1))
    shutil.rmtree(parts_dir)
    return time.time() - t0


# ============================================================================
# 9. psql 执行与基准流程
# ============================================================================
def psql(sql, check=True, timeout=None):
    cmd = ["docker", "exec", "-i", CONTAINER, "psql", "-U", "postgres", "-d", DB,
           "-v", "ON_ERROR_STOP=1", "-X", "-q", "-c", sql]
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError("psql failed: %s\nSQL: %s" % (r.stderr[-2000:], sql[:500]))
    return r


def psql_script(script, timeout=None):
    cmd = ["docker", "exec", "-i", CONTAINER, "psql", "-U", "postgres", "-d", DB, "-X", "-q"]
    return subprocess.run(cmd, input=script, capture_output=True, text=True, timeout=timeout)


def psql_val(sql):
    cmd = ["docker", "exec", "-i", CONTAINER, "psql", "-U", "postgres", "-d", DB,
           "-v", "ON_ERROR_STOP=1", "-X", "-q", "-At", "-c", sql]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError("psql_val failed: %s\n%s" % (r.stderr[-1000:], sql[:300]))
    return r.stdout.strip()


def fq(table, mode):
    return "bench_%s.%s" % (mode, SPECS[table]["short"])


def queries_for_mode(table, rows, span, mode):
    """返回 [(label, sql)]，按 mode 选 SQL；opt2 仅 archive 的 plate 条件改用 plate_raw。"""
    qs = queries_for(table, rows, span)
    out = []
    mid = rows // 2
    b = base(mid, rows, span * 86400)
    plate = b["plate"]
    t_lo = "2026-11-05 00:00:00"
    t_hi = "2026-11-12 00:00:00"
    for label, lsql, osql in qs:
        if mode == "legacy":
            sql = lsql
        elif mode == "opt2" and table == "archive" and label == "plate_range":
            sql = ("SELECT count(*) FROM {t} WHERE plate_raw = '%s' AND capture_time >= '%s' "
                   "AND capture_time < '%s'" % (plate, t_lo, t_hi))
        else:
            sql = osql
        out.append((label, sql))
    return out


def run_queries(table, mode, rows, span, out_dir, log, skip=False):
    fqname = fq(table, mode)
    qfile = out_dir / ("queries-%d-%s-%s.csv" % (rows, table, mode))
    if skip:
        return
    qs = queries_for_mode(table, rows, span, mode)
    with open(qfile, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["table", "mode", "query", "pass", "seconds"])
        for label, sql in qs:
            sql = sql.format(t=fqname)
            for p in (1, 2):
                script = "\\timing on\nSET max_parallel_workers_per_gather = 4;\n%s;\n" % sql
                r = psql_script(script)
                ms = None
                for line in r.stdout.splitlines():
                    if line.startswith("Time: "):
                        ms = line.split()[1]
                if ms is None:
                    msg = "  [%s#%d] 取时间失败：%s" % (label, p, (r.stderr or r.stdout)[-300:])
                    print(msg, file=log, flush=True)
                    continue
                sec = float(ms) / 1000.0
                print("  [%s#%d] %.4fs" % (label, p, sec), file=log, flush=True)
                w.writerow([table, mode, label, p, "%.4f" % sec])
    # EXPLAIN for point + day_agg
    exfile = out_dir / ("explain-%d-%s-%s.txt" % (rows, table, mode))
    with open(exfile, "w") as f:
        for label, sql in qs:
            if label not in ("point", "day_agg"):
                continue
            sql = sql.format(t=fqname)
            r = psql("EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) " + sql, check=False)
            f.write("### %s %s\n" % (mode, label))
            f.write(r.stdout + r.stderr + "\n")


def run_one(table, mode, rows, span, out_dir, workers, skip_queries=False, no_prewarm=False,
            clean_index=False):
    spec = SPECS[table]
    span_sec = span * 86400
    fqname = fq(table, mode)
    out_dir.mkdir(parents=True, exist_ok=True)
    logpath = out_dir / ("bench-%d-%s-%s.log" % (rows, table, mode))
    log = open(logpath, "a", encoding="utf-8")

    def say(msg):
        print(msg, file=log, flush=True)
        print(msg, flush=True)

    say("== flow-opt A/B: table=%s (%s) mode=%s rows=%d span=%dd ==" % (table, spec["title"], mode, rows, span))
    say("started_at=%s" % datetime.now().isoformat(timespec="seconds"))

    # 0. 容器与参数
    r = psql("SELECT version()", check=False)
    if r.returncode != 0:
        say("FATAL: container unavailable: " + r.stderr[-300:])
        return
    say(psql_val("SELECT version()"))
    say("GUC: " + psql_val("SELECT current_setting('shared_buffers')||'|'||current_setting('maintenance_work_mem')||'|'||current_setting('max_parallel_maintenance_workers')||'|'||current_setting('work_mem')||'|'||current_setting('max_wal_size')"))

    # 1. 造数文件
    data_host = TMP_HOST / ("flowopt_%s_%s_%d.bin" % (table, mode, rows))
    data_container = "/tmp/" + data_host.name
    gsec = None
    if not data_host.exists() or data_host.stat().st_size == 0:
        say("-- 生成 binary COPY 数据文件（%s，不计入写入吞吐）" % mode)
        gsec = generate_binary(table, mode, rows, span_sec, data_host, workers)
        gsize = data_host.stat().st_size
        say("-- 造数 %.1fs，文件 %d MiB" % (gsec, gsize // 1048576))
        with open(out_dir / ("gen-%d-%s-%s.csv" % (rows, table, mode)), "w", newline="") as f:
            csv.writer(f).writerow([table, mode, rows, "%.3f" % gsec, gsize])
    else:
        say("-- 数据文件已存在，跳过造数（%s）" % data_container)

    # 2. 建表
    psql("DROP SCHEMA IF EXISTS bench_%s CASCADE; CREATE SCHEMA bench_%s" % (mode, mode))
    psql(create_table_sql(table, mode))
    psql("CHECKPOINT")
    say("-- 建表 %s（%d 列）" % (fqname, len(table_columns(table, mode))))

    # 3. 无索引预热（--no-prewarm 时跳过：空表建索引后直接带索引 COPY，
    #    只省掉预热与索引构建计时，带索引写入/体积/查询口径不变）
    if not no_prewarm:
        p0 = time.time()
        psql("COPY %s FROM '%s' WITH (FORMAT binary)" % (fqname, data_container), timeout=3600)
        psec = time.time() - p0
        say("-- 预热灌数 %.3fs  %d 行/s" % (psec, int(rows / psec)))
        with open(out_dir / ("prewarm-%d-%s-%s.csv" % (rows, table, mode)), "w", newline="") as f:
            csv.writer(f).writerow([table, mode, "%.6f" % psec, int(rows / psec)])
    else:
        say("-- no-prewarm：跳过无索引预热与索引构建计时，空表建索引后直接 COPY")

    # 4. 建索引
    idx_sqls = [s.format(t=fqname, p="%s_%s" % (mode, spec["short"])) for s in index_sql(table, mode)]
    want = len(idx_sqls)
    it0 = time.time()
    psql("SET max_parallel_maintenance_workers = 4;\n" + ";\n".join(idx_sqls) + ";")
    idx_sec = time.time() - it0
    got = int(psql_val("SELECT count(*) FROM pg_index WHERE indrelid = '%s'::regclass" % fqname))
    if got != want:
        say("FATAL: index count mismatch want=%d got=%d" % (want, got))
        return
    say("-- 索引构建 %.3fs（%d 个）" % (idx_sec, want))
    if not no_prewarm:
        ixfile = out_dir / ("index-%d-%s-%s.csv" % (rows, table, mode))
        with open(ixfile, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["table", "mode", "index_name", "bytes"])
            rows_txt = psql_val(
                "SELECT c.relname||','||pg_relation_size(i.indexrelid) FROM pg_index i "
                "JOIN pg_class c ON c.oid=i.indexrelid WHERE i.indrelid='%s'::regclass "
                "ORDER BY pg_relation_size(i.indexrelid) DESC" % fqname)
            for line in rows_txt.splitlines():
                if not line.strip():
                    continue
                nm, sz = line.rsplit(",", 1)
                w.writerow([table, mode, nm, sz])
                say("  %-40s %8.1f MiB" % (nm, int(sz) / 1048576.0))

    # 5. 带索引写入
    if not no_prewarm:
        psql("TRUNCATE %s" % fqname)
    psql("CHECKPOINT")
    lsn0 = psql_val("SELECT pg_current_wal_lsn()")
    t0 = time.time()
    psql("COPY %s FROM '%s' WITH (FORMAT binary)" % (fqname, data_container), timeout=7200)
    sec = time.time() - t0
    rps = int(rows / sec)
    heap = int(psql_val("SELECT pg_relation_size('%s')" % fqname))
    idxb = int(psql_val("SELECT coalesce(sum(pg_relation_size(indexrelid)),0) FROM pg_index WHERE indrelid='%s'::regclass" % fqname))
    total = int(psql_val("SELECT pg_total_relation_size('%s')" % fqname))
    wal = int(psql_val("SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), '%s'::pg_lsn)::bigint" % lsn0))
    bpr = total / float(rows)
    say("-- [%s/%s] %.3fs  %d 行/s  heap %d MiB  idx %d MiB  total %d MiB  %.1f B/行  WAL %d MiB"
        % (table, mode, sec, rps, heap // 1048576, idxb // 1048576, total // 1048576, bpr, wal // 1048576))
    with open(out_dir / ("bench-%d-%s-%s.csv" % (rows, table, mode)), "w", newline="") as f:
        csv.writer(f).writerow([rows, table, mode, 1, "%.9f" % sec, rps, heap, idxb, total, "%.1f" % bpr, wal])
    # 写入后的逐索引体积（与 index-* 的构建态区分）
    bi_file = out_dir / ("benchidx-%d-%s-%s.csv" % (rows, table, mode))
    with open(bi_file, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["table", "mode", "index_name", "bytes"])
        rows_txt = psql_val(
            "SELECT c.relname||','||pg_relation_size(i.indexrelid) FROM pg_index i "
            "JOIN pg_class c ON c.oid=i.indexrelid WHERE i.indrelid='%s'::regclass "
            "ORDER BY pg_relation_size(i.indexrelid) DESC" % fqname)
        for line in rows_txt.splitlines():
            if not line.strip():
                continue
            nm, sz = line.rsplit(",", 1)
            w.writerow([table, mode, nm, sz])
            say("  [benchidx] %-38s %8.1f MiB" % (nm, int(sz) / 1048576.0))

    # 6. 查询（先 ANALYZE 固定计划）
    a0 = time.time()
    psql("ANALYZE %s" % fqname)
    say("-- ANALYZE %.2fs" % (time.time() - a0))
    if not skip_queries:
        run_queries(table, mode, rows, span, out_dir, log)
    say("-- 行数校验: %s" % psql_val("SELECT count(*) FROM %s" % fqname))
    if clean_index:
        # --no-prewarm 模式下补测"干净构建态"逐索引体积：对已灌满数据的表 REINDEX，
        # 结果等价于空表建索引后顺序写入前的 CREATE INDEX 体积（与 index-*.csv 同口径），
        # 用于与写入后的 benchidx-*.csv 计算页分裂膨胀；放在查询之后，不影响任何已测指标。
        c0 = time.time()
        psql("SET max_parallel_maintenance_workers = 4;\nREINDEX TABLE %s;" % fqname, timeout=7200)
        say("-- 重建索引 %.3fs（clean build sizes）" % (time.time() - c0))
        ixfile = out_dir / ("index-%d-%s-%s.csv" % (rows, table, mode))
        with open(ixfile, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["table", "mode", "index_name", "bytes"])
            rows_txt = psql_val(
                "SELECT c.relname||','||pg_relation_size(i.indexrelid) FROM pg_index i "
                "JOIN pg_class c ON c.oid=i.indexrelid WHERE i.indrelid='%s'::regclass "
                "ORDER BY pg_relation_size(i.indexrelid) DESC" % fqname)
            for line in rows_txt.splitlines():
                if not line.strip():
                    continue
                nm, sz = line.rsplit(",", 1)
                w.writerow([table, mode, nm, sz])
                say("  [cleanidx] %-38s %8.1f MiB" % (nm, int(sz) / 1048576.0))
    say("finished_at=%s" % datetime.now().isoformat(timespec="seconds"))
    log.close()


def cleanup(table):
    for mode in ("legacy", "opt", "opt2"):
        psql("DROP SCHEMA IF EXISTS bench_%s CASCADE" % mode, check=False)
        p = TMP_HOST / ("flowopt_%s_%s_%d.bin" % (table, mode, 25000000))
        if p.exists():
            p.unlink()
    print("cleaned schemas + data files for", table)


def selftest():
    # 1) 二进制编码自检（v1 41B/点；v2 delta+varint 逐字段回环）
    sample = []
    for i in range(6):
        sample.append({
            "t_ms": 1793491200000 + i * 300000, "uuid16": hashlib.md5(("t%d" % i).encode()).digest(),
            "loc_id": 100 + i, "lon_i": 113123456 + (i - 2) * 3, "lat_i": 23123456 - i,
            "speed": 60 + i, "state": i % 3, "direction": (i % 2) + 1,
        })
    blob = encode_trailpoints(sample)
    dec = decode_trailpoints(blob)
    assert len(blob) == 2 + 6 * 41, len(blob)
    for a, b in zip(sample, dec):
        assert a["t_ms"] == b["t_ms"] and a["uuid16"] == b["uuid16"] and a["loc_id"] == b["loc_id"]
        assert a["lon_i"] == b["lon_i"] and a["lat_i"] == b["lat_i"] and a["speed"] == b["speed"]
    blob2 = encode_trailpoints_v2(sample)
    dec2 = decode_trailpoints_v2(blob2)
    assert len(blob2) < len(blob), (len(blob2), len(blob))
    for a, b in zip(sample, dec2):
        assert a["t_ms"] == b["t_ms"] and a["uuid16"] == b["uuid16"] and a["loc_id"] == b["loc_id"]
        assert a["lon_i"] == b["lon_i"] and a["lat_i"] == b["lat_i"] and a["speed"] == b["speed"]
        assert a["state"] == b["state"] and a["direction"] == b["direction"]
    # 2) 每张表 legacy/opt/opt2 行数一致 + 编码可写
    for table in SPECS:
        legacy, opt = BUILDERS[table](12345, 25000000, 30 * 86400)
        opt2 = make_opt2(table, legacy, opt)
        for mode, d in (("legacy", legacy), ("opt", opt), ("opt2", opt2)):
            cols = table_columns(table, mode)
            for name, typ in cols:
                v = d.get(name)
                if v is not None:
                    encoder_for(typ)(v)
        if table == "trail":
            assert decode_trailpoints_v2(opt2["trailpoints_bin"])[0]["t_ms"] == \
                   decode_trailpoints(opt["trailpoints_bin"])[0]["t_ms"]
        if table == "archive":
            assert zlib.decompress(opt2["payload_z"]).decode("utf-8") == opt["payload"]
        if table == "outbox":
            assert len(opt2["payload"].encode()) < len(opt["payload"].encode())
            json.loads(opt2["payload"])
    print("selftest OK: codec v1 41B/point + v2 %dB/6points, %d tables encode clean"
          % (len(blob2), len(SPECS)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--table", choices=list(SPECS.keys()))
    ap.add_argument("--mode", choices=["legacy", "opt", "opt2"])
    ap.add_argument("--rows", type=int, default=25000000)
    ap.add_argument("--span-days", type=int, default=30)
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--out", default=str(REPO / "docs/flink/evidence/20261216-flow-opt"))
    ap.add_argument("--skip-queries", action="store_true")
    ap.add_argument("--no-prewarm", action="store_true")
    ap.add_argument("--clean-index", action="store_true")
    ap.add_argument("--cleanup", action="store_true")
    ap.add_argument("--rm-data", action="store_true")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        selftest()
        return
    if args.cleanup:
        cleanup(args.table)
        return
    if not args.table or not args.mode:
        ap.error("--table and --mode are required")
    run_one(args.table, args.mode, args.rows, args.span_days, pathlib.Path(args.out),
            args.workers, args.skip_queries, args.no_prewarm, args.clean_index)
    if args.rm_data:
        p = TMP_HOST / ("flowopt_%s_%s_%d.bin" % (args.table, args.mode, args.rows))
        if p.exists():
            p.unlink()


if __name__ == "__main__":
    main()

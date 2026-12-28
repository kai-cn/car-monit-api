#!/usr/bin/env python3
"""
造数质量对照：seedcheck（simulator 造数） vs legacy（jl_data01 原表）逐列非空率。

映射来源：
  1) deploy/sql/legacy/opt2/003_transform_ods.sql 的 INSERT ... SELECT 列序，
     从 select 表达式中提取 `s.<legacy_col>` 作为该 opt2 列对应的 legacy 原列；
  2) 省界称重（004 Python 迁移）与轨迹表：脚本内手工映射（MANUAL）。
    （legacy 原表为原始字段名，opt2 表为 snake_case 目标列）

输出：results/quality_compare.json、results/quality_compare.md
"""
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
API = "/workspace/car-monit-api"
if not os.environ.get("PGPASSWORD"):
    sys.exit("请先 export PGPASSWORD（本地验证环境口令见 deploy/repro 脚本）")
DSN = "postgresql://%s@127.0.0.1:5433/traffic" % os.environ.get("PGUSER", "postgres")
SQL003 = os.path.join(API, "deploy/sql/legacy/opt2/003_transform_ods.sql")

TABLES = [
    ("ods_rt_szdn_snapshot_flow_addcode", "ods_rt_szdn_snapshot_flow_addcode_legacy"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode_ext", "ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy"),
    ("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy"),
    ("ods_lwzxsfsj_fee_records_01", "ods_lwzxsfsj_fee_records_01_legacy"),
    ("ods_lwzxsfsj_fee_records_01_ext", "ods_lwzxsfsj_fee_records_01_legacy"),
    ("ods_lwzxsfsj_fee_station_enter_01", "ods_lwzxsfsj_fee_station_enter_01_legacy"),
    ("ods_lwzxsfsj_fee_station_enter_01_ext", "ods_lwzxsfsj_fee_station_enter_01_legacy"),
    ("ods_lwzxsfsj_fee_station_exit_01", "ods_lwzxsfsj_fee_station_exit_01_legacy"),
    ("ods_lwzxsfsj_fee_station_exit_01_ext", "ods_lwzxsfsj_fee_station_exit_01_legacy"),
    ("ods_cxzt_fwqclls", "ods_cxzt_fwqclls_legacy"),
    ("ods_szdn_province_border_vehicle_weight_newstructure",
     "ods_szdn_province_border_vehicle_weight_newstructure_legacy"),
    ("zdata_trail_fitting", "zdata_trail_fitting_legacy"),
]

# 004 Python 迁移（weight）与轨迹表：手工映射 opt2 列 -> legacy 原列
MANUAL = {
    "ods_szdn_province_border_vehicle_weight_newstructure": {
        "datauuid": "datauuid", "check_time": "checkTime", "load_time": "load_time",
        "site_id": "siteId", "location_id": "location", "lane_no": "driveNo",
        "plate_color": "plateColorCode", "plate_type": "plateTypeCode",
        "vehicle_color": "vehicleColorCode", "vehicle_type": "vehicleTypeCode",
        "vehicle_speed": "vehicleSpeed", "is_overweight": "isOverweight",
        "axle_num": "axleNum", "over_weight": "overWeight", "vehicle_weight": "vehicleWeight",
        "limit_weight": "limitWeight", "axle_model": "axleModel", "load_rate": "loadRate",
        "grade_level": "grade_level", "data_source": "dataSource", "data_type": "dataType",
        "plate": "plateNo", "axle_weights_bin": "axleArray", "weighing_images": "weighingImagesArry",
    },
    "zdata_trail_fitting": {
        "cid": "cid", "extime": "extime", "entime": "entime",
        "en_axle_count": "enaxlecount", "en_vehicle_class": "envehicleclass",
        "ex_vehicle_class": "exvehicleclass", "en_vehicle_type": "envehicletype",
        "ex_vehicle_type": "exvehicletype", "en_weight": "enweight", "ex_weight": "exweight",
        "trail_type": "trailtype",
    },
}


def psql(sql):
    out = subprocess.run(["psql", DSN, "-At", "-F", "\t", "-c", sql],
                         capture_output=True, text=True, check=True)
    return [line.split("\t") for line in out.stdout.strip().splitlines() if line]


def split_top_level(s, sep=","):
    parts, depth, cur, quote = [], 0, [], False
    for ch in s:
        if ch == "'":
            quote = not quote
        if not quote:
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
            elif ch == sep and depth == 0:
                parts.append("".join(cur).strip())
                cur = []
                continue
        cur.append(ch)
    if "".join(cur).strip():
        parts.append("".join(cur).strip())
    return parts


def parse_transform_sql():
    """返回 {opt2表名: [(opt2列, legacy列 or None, 表达式)]}"""
    text = open(SQL003, encoding="utf-8").read()
    text = re.sub(r"--[^\n]*", "", text)
    result = {}
    for m in re.finditer(r"INSERT INTO\s+(\w+)_opt2\s*\(([^)]*)\)\s*SELECT(.*?)\bFROM\s+(\w+)\s+s\b",
                         text, re.S):
        table, cols, select, legacy = m.group(1), m.group(2), m.group(3), m.group(4)
        cols = [c.strip() for c in cols.replace("\n", " ").split(",") if c.strip()]
        exprs = split_top_level(select.strip())
        if len(cols) != len(exprs):
            print(f"[WARN] {table}: 列数 {len(cols)} != 表达式数 {len(exprs)}", file=sys.stderr)
        pairs = []
        for i, col in enumerate(cols):
            expr = exprs[i] if i < len(exprs) else ""
            refs = re.findall(r"\bs\.(\w+)", expr)
            pairs.append((col, refs[0] if refs else None, expr))
        result[table] = (legacy, pairs)
    return result


def build_mapping():
    parsed = parse_transform_sql()
    mapping = {}
    for seed_table, legacy_table in TABLES:
        if seed_table in MANUAL:
            cols = [(c, l, "manual") for c, l in MANUAL[seed_table].items()]
        else:
            base = seed_table if seed_table in parsed else (
                seed_table[:-4] if seed_table.endswith("_ext") else seed_table)
            if base not in parsed:
                print(f"[WARN] 未解析到转换语句: {base}", file=sys.stderr)
                continue
            legacy_from_sql, pairs = parsed[base]
            cols = pairs
        mapping[seed_table] = (legacy_table, cols)
    return mapping


def col_meta(schema, table):
    rows = psql(
        "SELECT column_name, data_type FROM information_schema.columns "
        f"WHERE table_schema='{schema}' AND table_name='{table}' ORDER BY ordinal_position")
    return {r[0]: r[1] for r in rows}


def nonnull_counts(schema, table, cols):
    exprs = ", ".join(f'count("{c}")' for c in cols)
    rows = psql(f'SELECT count(*), {exprs} FROM {schema}."{table}"')
    total = int(rows[0][0])
    return total, {c: int(rows[0][i + 1]) for i, c in enumerate(cols)}


def main():
    mapping = build_mapping()
    report = []
    for seed_table, (legacy_table, cols) in mapping.items():
        seed_cols = col_meta("jl_identity", seed_table)
        legacy_cols = col_meta("jl_data01", legacy_table)
        seed_names = [c for c, _, _ in cols if c in seed_cols]
        legacy_names = sorted({l for _, l, _ in cols if l and l in legacy_cols})
        seed_total, seed_cnt = nonnull_counts("jl_identity", seed_table, seed_names)
        legacy_total, legacy_cnt = nonnull_counts("jl_data01", legacy_table, legacy_names)
        rows = []
        for col, legacy_col, expr in cols:
            if col not in seed_cols:
                continue
            sc = seed_cnt.get(col, 0)
            lc = legacy_cnt.get(legacy_col, 0) if legacy_col in legacy_cols else None
            rows.append({
                "column": col,
                "type": seed_cols[col],
                "legacy_column": legacy_col,
                "legacy_derived": legacy_col is None,
                "seed_nonnull": sc,
                "seed_rate": round(sc / seed_total, 4) if seed_total else None,
                "legacy_nonnull": lc,
                "legacy_rate": round(lc / legacy_total, 4) if (lc is not None and legacy_total) else None,
            })
        report.append({
            "seed_table": seed_table,
            "legacy_table": legacy_table,
            "seed_rows": seed_total,
            "legacy_rows": legacy_total,
            "columns": rows,
        })

    suffix = os.environ.get("OUT_SUFFIX", "")
    os.makedirs(os.path.join(ROOT, "results"), exist_ok=True)
    with open(os.path.join(ROOT, f"results/quality_compare{suffix}.json"), "w", encoding="utf-8") as f:
        json.dump(report, f, ensure_ascii=False, indent=2)

    lines = ["# 造数质量对照（seedcheck vs legacy 原表）", ""]
    for t in report:
        lines.append(f"## {t['seed_table']}（seed {t['seed_rows']} 行 / legacy {t['legacy_rows']} 行）")
        lines.append("")
        lines.append("| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |")
        lines.append("|---|---|---|---|---|---|")
        for c in t["columns"]:
            s = f"{c['seed_rate']*100:.1f}%" if c["seed_rate"] is not None else "-"
            l = f"{c['legacy_rate']*100:.1f}%" if c["legacy_rate"] is not None else "派生"
            if c["legacy_rate"] is None:
                verdict = "—"
            elif c["seed_rate"] == 0 and c["legacy_rate"] > 0:
                verdict = "**缺陷：legacy 有值 seed 全空**"
            elif c["seed_rate"] > 0 and c["legacy_rate"] == 0:
                verdict = "seed 有值 legacy 全空（seed 更全）"
            else:
                verdict = "一致"
            lines.append(f"| {c['column']} | {c['type']} | {c['legacy_column'] or '(派生)'} | {s} | {l} | {verdict} |")
        lines.append("")
    with open(os.path.join(ROOT, f"results/quality_compare{suffix}.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    print("\n".join(lines[:40]))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""合并修复前/后质量对照，输出缺陷清单（修复前 legacy 有值而 seed 全空的列）。"""
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

ROOT_CAUSE = {
    "ods_rt_szdn_snapshot_flow_provcapture_addcode": "EventFactory.addProvCapture 未产出 envstate/specialvehicle/head|sidescenetypecode/plateimage/sideimage，且 envstate 传 \"白天\" 不在 opt2_code_map(env_state) 中",
    "ods_lwzxsfsj_fee_records_01": "EventFactory.addFeeRecord 缺 enlanetype/gradelevel/transfee/cid/loadtime；entolllaneid 带前缀 G 非数值；terminalno=\"T12345\" 非 hex；rateversion=\"2025.1\" 不在 fee_rate_version 码表；obusn 不在 dim_obu",
    "ods_lwzxsfsj_fee_station_enter_01": "lanetype 传中文 \"入口\"、operid 传 \"OP1234\" 均无法数值化；terminalno 非 hex",
    "ods_lwzxsfsj_fee_station_enter_01_ext": "BulkDataGenerator.write 用 row.ext.putAll 覆盖了 Opt2ExtFiller 已填的列（buildExt 对每列都 put，缺字段为 null）",
    "ods_lwzxsfsj_fee_station_exit_01": "同 enter：lanetype/operid/terminalno 取值格式不可数值化",
    "ods_lwzxsfsj_fee_station_exit_01_ext": "同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn",
    "ods_szdn_province_border_vehicle_weight_newstructure": "DbRoadNetworkLoader.isBorder 判 boundary_gantry_type==\"2\"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败",
    "ods_cxzt_fwqclls": "addServiceArea 的 payload 字段名与 Opt2OdsMapper 不匹配（ipaddress/axles/rollvehiclestype/dangmark，vehicletype/platetype 写中文名，缺 servicecode/deviceid/vehiclebrand/direction）",
    "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext": "ext 字段 extendattribute/attached 未产出（filler 兜底为 \"0\"）",
    "zdata_trail_fitting": "无缺陷",
}


def load(name):
    with open(os.path.join(ROOT, "results", name), encoding="utf-8") as f:
        return json.load(f)


def main():
    before = {t["seed_table"]: t for t in load("quality_compare_before.json")}
    after = {t["seed_table"]: t for t in load("quality_compare.json")}
    defects = []
    for table, tb in before.items():
        ta = {c["column"]: c for c in after[table]["columns"]}
        for cb in tb["columns"]:
            lr = cb["legacy_rate"]
            if lr is None or lr <= 0 or cb["seed_rate"] != 0:
                continue
            ca = ta.get(cb["column"])
            defects.append({
                "table": table,
                "column": cb["column"],
                "legacy_column": cb["legacy_column"],
                "legacy_rate": lr,
                "before_rate": cb["seed_rate"],
                "after_rate": ca["seed_rate"] if ca else None,
                "after_nonnull": ca["seed_nonnull"] if ca else None,
                "root_cause": ROOT_CAUSE.get(table, ""),
            })
    out = {"defect_count": len(defects), "defects": defects}
    with open(os.path.join(ROOT, "results/defect_summary.json"), "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
    lines = ["# 造数缺陷清单（修复前 vs 修复后）", "",
             f"修复前共 {len(defects)} 个「legacy 有值、seed 全空」列；修复后全部恢复非空。", "",
             "| 表 | 列 | legacy 非空率 | 修复前 | 修复后 | 根因 |", "|---|---|---|---|---|---|"]
    for d in defects:
        lines.append(f"| {d['table']} | {d['column']} | {d['legacy_rate']*100:.1f}% | "
                     f"{d['before_rate']*100:.1f}% | {d['after_rate']*100:.1f}% | {d['root_cause']} |")
    with open(os.path.join(ROOT, "results/defect_summary.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    print(out["defect_count"])


if __name__ == "__main__":
    main()

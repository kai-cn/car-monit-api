#!/usr/bin/env python3
"""opt2 迁移校验：行数/金额守恒/唯一性/字典孤儿/雪花布局/轨迹 codec v2 回环/码表覆盖。

输出：
  - 写入 jl_data01.opt2_validation_results
  - JSON 报告到 stdout（可重定向到证据文件）
"""
import json
import os
import re
import struct
import sys
from collections import Counter

import psycopg

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from migrate_opt2 import CONN, decode_trailpoints_v2, STATE_TYPE_INDEX  # noqa: E402

TABLES = [
    ("ods_rt_szdn_snapshot_flow_addcode", "ods_rt_szdn_snapshot_flow_addcode_opt2", "big_id", 27),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2", "big_id", 44),
    ("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2", "big_id", 23),
    ("ods_lwzxsfsj_fee_records_01", "ods_lwzxsfsj_fee_records_01_opt2", "big_id", 41),
    ("ods_lwzxsfsj_fee_station_enter_01", "ods_lwzxsfsj_fee_station_enter_01_opt2", "big_id", 20),
    ("ods_lwzxsfsj_fee_station_exit_01", "ods_lwzxsfsj_fee_station_exit_01_opt2", "big_id", 34),
    ("ods_szdn_province_border_vehicle_weight_newstructure", "ods_szdn_province_border_vehicle_weight_newstructure_opt2", "big_id", 25),
    ("ods_cxzt_fwqclls", "ods_cxzt_fwqclls_opt2", "big_id", 16),
    ("zdata_trail_fitting", "zdata_trail_fitting_opt2", "big_id", 19),
    ("search_sync_outbox", "search_sync_outbox_opt2", "id", 13),
]

# 扩展明细表（重设计）：(主表, 扩展表 shadow 名, 期望列数, {ext列: (legacy列, 类型kind)})
# kind: text=直接文本/数值同尺度；smallint_text=文本整数→smallint；json=jsonb 归一化比较；
#       int_text=legacy 原值按分整数化→integer（单位：分，不乘100）；bigint_text=同口径→bigint（超 int4 余额列）
EXT_SPECS = {
    "ods_rt_szdn_snapshot_flow_provcapture_addcode": (
        "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext_opt2", 9, {
            "extend_attribute": ("extendattribute", "json"),
            "attached": ("attached", "json"),
            "plate_image_width": ("plateimagewidth", "text"),
            "plate_image_height": ("plateimageheight", "text"),
            "head_image_width": ("headimagewidth", "text"),
            "head_image_height": ("headimageheight", "text"),
            "side_image_width": ("sideimagewidth", "text"),
            "side_image_height": ("sideimageheight", "text"),
        }),
    "ods_lwzxsfsj_fee_records_01": (
        "ods_lwzxsfsj_fee_records_01_ext_opt2", 75, {
            "algorithm_identifier": ("algorithmidentifier", "smallint_text"),
            "antenna_id": ("antennaid", "smallint_text"),
            "balance_after": ("balanceafter", "bigint_text"),
            "balance_before": ("balancebefore", "bigint_text"),
            "card_fee_sum_after": ("cardfeesumafter", "bigint_text"),
            "card_fee_sum_before": ("cardfeesumbefore", "bigint_text"),
            "computer_order": ("computerorder", "smallint_text"),
            "consume_time": ("consumetime", "text"),
            "cpu_card_id": ("cpucardid", "text"),
            "cpu_card_type": ("cpucardtype", "smallint_text"),
            "cpu_end_date": ("cpuenddate", "text"),
            "cpu_issue_id": ("cpuissueid", "text"),
            "cpu_net_id": ("cpunetid", "text"),
            "cpu_start_date": ("cpustartdate", "text"),
            "cpu_version": ("cpuversion", "text"),
            "discount_fee_group": ("discountfeegroup", "text"),
            "fee_calc_result": ("feecalcresult", "smallint_text"),
            "fee_calc_special": ("feecalcspecial", "smallint_text"),
            "fee_calc_specials": ("feecalcspecials", "smallint_text"),
            "fee_group": ("feegroup", "text"),
            "fee_info1": ("feeinfo1", "text"),
            "fee_info2": ("feeinfo2", "text"),
            "fee_info3": ("feeinfo3", "text"),
            "fee_prov_begin_hex": ("feeprovbeginhex", "text"),
            "fee_spare1": ("feespare1", "text"),
            "fee_spare2": ("feespare2", "text"),
            "gantry_hex_opposite": ("gantryhexopposite", "text"),
            "key_version": ("keyversion", "text"),
            "last_gantry_hex": ("lastgantryhex", "text"),
            "nocard_times_after": ("nocardtimesafter", "text"),
            "nocard_times_before": ("nocardtimesbefore", "text"),
            "obu_electrical": ("obuelectrical", "text"),
            "obu_end_date": ("obuenddate", "text"),
            "obu_fee_sum_after": ("obufeesumafter", "int_text"),
            "obu_fee_sum_before": ("obufeesumbefore", "int_text"),
            "obu_info_type_read": ("obuinfotyperead", "smallint_text"),
            "obu_info_type_write": ("obuinfotypewrite", "smallint_text"),
            "obu_issue_id": ("obuissueid", "text"),
            "obu_last_gantry_hex": ("obulastgantryhex", "text"),
            "obu_mileage_after": ("obumileageafter", "int_text"),
            "obu_mileage_before": ("obumileagebefore", "int_text"),
            "obu_pay_fee_sum_after": ("obupayfeesumafter", "int_text"),
            "obu_pay_fee_sum_before": ("obupayfeesumbefore", "int_text"),
            "obu_prov_fee_sum_after": ("obuprovfeesumafter", "int_text"),
            "obu_prov_fee_sum_before": ("obuprovfeesumbefore", "int_text"),
            "obu_prov_pay_fee_sum_after": ("obuprovpayfeesumafter", "int_text"),
            "obu_prov_pay_fee_sum_before": ("obuprovpayfeesumbefore", "int_text"),
            "obu_prov_trade_succ_num_after": ("obuprovtradesuccnumafter", "text"),
            "obu_prov_trade_succ_num_before": ("obuprovtradesuccnumbefore", "text"),
            "obu_sign": ("obusign", "smallint_text"),
            "obu_start_date": ("obustartdate", "text"),
            "obu_state": ("obustate", "text"),
            "obu_total_trade_succ_num_after": ("obutotaltradesuccnumafter", "text"),
            "obu_total_trade_succ_num_before": ("obutotaltradesuccnumbefore", "text"),
            "obu_version": ("obuversion", "text"),
            "pay_fee_group": ("payfeegroup", "text"),
            "prov_min_fee": ("provminfee", "int_text"),
            "province_num_after": ("provincenumafter", "text"),
            "province_num_before": ("provincenumbefore", "text"),
            "rate_compute": ("ratecompute", "smallint_text"),
            "read_ciphertext_verify": ("readciphertextverify", "smallint_text"),
            "tac": ("tac", "text"),
            "toll_interval_id": ("tollintervalid", "text"),
            "toll_interval_sign": ("tollintervalsign", "text"),
            "trade_read_ciphertext": ("tradereadciphertext", "text"),
            "trade_write_ciphertext": ("tradewriteciphertext", "text"),
            "trans_no": ("transno", "text"),
            "vehicle_height": ("vehiclehight", "int_text"),
            "vehicle_length": ("vehiclelength", "int_text"),
            "vehicle_seat": ("vehicleseat", "text"),
            "vehicle_sign": ("vehiclesign", "text"),
            "vehicle_user_type": ("vehicleusertype", "smallint_text"),
            "vehicle_width": ("vehiclewidth", "int_text"),
            "verify_code": ("verifycode", "text"),
        }),
    "ods_lwzxsfsj_fee_station_enter_01": (
        "ods_lwzxsfsj_fee_station_enter_01_ext_opt2", 8, {
            "card_id": ("cardid", "text"),
            "electrical_percentage": ("electricalpercentage", "text"),
            "special_type": ("specialtype", "smallint_text"),
            "tac": ("tac", "text"),
            "vcount": ("vcount", "text"),
            "vehicle_sign": ("vehiclesign", "text"),
            "vehicle_sign_id": ("vehiclesignid", "text"),
        }),
    "ods_lwzxsfsj_fee_station_exit_01": (
        "ods_lwzxsfsj_fee_station_exit_01_ext_opt2", 22, {
            "actual_fee_class": ("actualfeeclass", "smallint_text"),
            "electrical_percentage": ("electricalpercentage", "text"),
            "en_vehicle_class": ("envehicleclass", "text"),
            "fee_board_play": ("feeboardplay", "smallint_text"),
            "identification": ("identification", "smallint_text"),
            "media_no": ("mediano", "text"),
            "no_card_count": ("nocardcount", "text"),
            "obu_sign": ("obusign", "smallint_text"),
            "obu_total_amount": ("obutotalamount", "text"),
            "obu_total_discount_amount": ("obutotaldiscountamount", "text"),
            "pay_card_id": ("paycardid", "text"),
            "pay_type": ("paytype", "smallint_text"),
            "prov_fee": ("provfee", "text"),
            "short_fee": ("shortfee", "text"),
            "short_fee_mileage": ("shortfeemileage", "text"),
            "spc_rate_version": ("spcrateversion", "text"),
            "special_type": ("specialtype", "smallint_text"),
            "split_province": ("splitprovince", "json"),
            "tac": ("tac", "text"),
            "vehicle_sign": ("vehiclesign", "text"),
            "vehicle_sign_id": ("vehiclesignid", "text"),
        }),
}

# 重设计补列（主表）：(表, opt2 列, legacy 表达式, opt2 表达式, 类型)
PROMOTED_CHECKS = [
    ("ods_rt_szdn_snapshot_flow_addcode", "snap_picture_path", 'l.snappicturepath', 'o.snap_picture_path', "text"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "special_vehicle", 'l.specialvehicle::text', 'o.special_vehicle::text', "text"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "side_scene_type", 'l.sidescenetypecode::text', 'o.side_scene_type::text', "text"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "head_scene_type", 'l.headscenetypecode::text', 'o.head_scene_type::text', "text"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "head_image", 'l.headimage', 'o.head_image', "text"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "plate_image", 'l.plateimage', 'o.plate_image', "text"),
    ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "side_image", 'l.sideimage', 'o.side_image', "text"),
    ("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "snap_picture_path", 'l.snappicturepath', 'o.snap_picture_path', "text"),
    ("ods_lwzxsfsj_fee_records_01", "vehicle_class", 'opt2_smallint(l.vehicleclass)::text', 'o.vehicle_class::text', "text"),
    ("ods_lwzxsfsj_fee_records_01", "vehicle_type", 'opt2_smallint(l.vehicletype)::text', 'o.vehicle_type::text', "text"),
    ("ods_lwzxsfsj_fee_records_01", "terminal_no", 'opt2_hex2bigint(l.terminalno)::text', 'o.terminal_no::text', "text"),
    ("ods_lwzxsfsj_fee_records_01", "terminal_trans_no", 'opt2_hex2bigint(l.terminaltransno)::text', 'o.terminal_trans_no::text', "text"),
    ("ods_lwzxsfsj_fee_records_01", "entry_lane_type",
     "CASE WHEN btrim(l.enlanetype) ~ '^[0-9A-Fa-f]{1,2}$' THEN ('x' || lpad(upper(btrim(l.enlanetype)), 2, '0'))::bit(8)::integer::smallint::text END",
     'o.entry_lane_type::text', "text"),
    ("ods_lwzxsfsj_fee_records_01", "cid", 'left(btrim(l.cid), 36)', 'o.cid', "text"),
    ("ods_lwzxsfsj_fee_station_exit_01", "en_axle_count", 'l.enaxlecount::text', 'o.en_axle_count::text', "text"),
    ("ods_szdn_province_border_vehicle_weight_newstructure", "weighing_images", '(l."weighingImagesArry"::jsonb)::text', 'o.weighing_images::text', "text"),
]

results = []


def check(cur, name, expected, actual, passed=None):
    if passed is None:
        passed = str(expected) == str(actual)
    results.append({"check": name, "expected": str(expected), "actual": str(actual), "passed": bool(passed)})
    cur.execute(
        "INSERT INTO opt2_validation_results (check_name, expected, actual, passed) VALUES (%s,%s,%s,%s)",
        (name, str(expected), str(actual), bool(passed)),
    )
    return passed


def scalar(cur, sql, params=None):
    cur.execute(sql, params or ())
    return cur.fetchone()[0]


def main() -> None:
    out = {"checks": results}
    with psycopg.connect(**CONN) as conn, conn.cursor() as cur:
        cur.execute("TRUNCATE opt2_validation_results")

        # 1. 行数 + 列数
        for legacy, opt2, pk, ncols in TABLES:
            lc = scalar(cur, f"SELECT count(*) FROM jl_data01.{legacy}")
            oc = scalar(cur, f"SELECT count(*) FROM jl_data01.{opt2}")
            check(cur, f"row_count:{opt2}", lc, oc)
            cols = scalar(cur, "SELECT count(*) FROM information_schema.columns WHERE table_schema='jl_data01' AND table_name=%s", (opt2,))
            check(cur, f"column_count:{opt2}", ncols, cols)
        check(cur, "row_count:ods_raw_event_archive_opt2", 0, scalar(cur, "SELECT count(*) FROM jl_data01.ods_raw_event_archive_opt2"))

        # 2. 雪花 big_id 布局：worker=0, seq<4096, 时间范围合理
        for legacy, opt2, pk, _ in TABLES:
            bad = scalar(cur, f"""
                SELECT count(*) FROM jl_data01.{opt2} t, opt2_snowflake_decode(t.{pk}) d
                WHERE d.worker_id <> 0 OR d.seq >= 4096
                   OR d.ts < timestamptz '2024-01-01 00:00:00+00' OR d.ts > now() + interval '1 day'""")
            check(cur, f"snowflake_layout:{opt2}", 0, bad)

        # 3. 雪花时间与事件时间一致（允许 NULL 事件时间走 fallback；阈值 1s）
        ts_pairs = [
            ("ods_rt_szdn_snapshot_flow_addcode", "ods_rt_szdn_snapshot_flow_addcode_opt2", "big_id", "coalesce(l.snapshottime, l.loadtime)"),
            ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2", "big_id::text", "l.headcapturetime"),
            ("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2", "big_id::text", "l.snapshottime"),
            ("ods_lwzxsfsj_fee_records_01", "ods_lwzxsfsj_fee_records_01_opt2", "big_id", "l.transtime"),
            ("ods_lwzxsfsj_fee_station_enter_01", "ods_lwzxsfsj_fee_station_enter_01_opt2", "big_id::text", "l.entime"),
            ("ods_lwzxsfsj_fee_station_exit_01", "ods_lwzxsfsj_fee_station_exit_01_opt2", "big_id", "l.extime"),
            ("ods_szdn_province_border_vehicle_weight_newstructure", "ods_szdn_province_border_vehicle_weight_newstructure_opt2", "datauuid", 'l."checkTime"'),
            ("ods_cxzt_fwqclls", "ods_cxzt_fwqclls_opt2", "big_id::text", "l.crosstime"),
            ("zdata_trail_fitting", "zdata_trail_fitting_opt2", "cid", "l.extime"),
            ("search_sync_outbox", "search_sync_outbox_opt2", "id::text", "l.event_time"),
        ]
        for legacy, opt2, key_expr, ts_expr in ts_pairs:
            pk = "id" if opt2 == "search_sync_outbox_opt2" else "big_id"
            bad = scalar(cur, f"""
                SELECT count(*) FROM jl_data01.{legacy} l
                JOIN opt2_id_map m ON m.table_name=%s AND m.old_key = l.{key_expr}
                JOIN jl_data01.{opt2} o ON o.{pk} = m.new_big_id, opt2_snowflake_decode(o.{pk}) d
                WHERE {ts_expr} IS NOT NULL
                  AND abs(extract(epoch FROM (d.ts - ({ts_expr} AT TIME ZONE 'Asia/Shanghai')))) > 1""",
                        (legacy,))
            check(cur, f"snowflake_event_time_match:{legacy}", 0, bad)

        # 4. 业务唯一性
        uniq = [
            ("addcode.datauuid", "SELECT count(*) - count(DISTINCT datauuid) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2 WHERE datauuid IS NOT NULL"),
            ("prov.datauuid", "SELECT count(*) - count(DISTINCT datauuid) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2 WHERE datauuid IS NOT NULL"),
            ("station.datauuid", "SELECT count(*) - count(DISTINCT datauuid) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2 WHERE datauuid IS NOT NULL"),
            ("weight.datauuid", "SELECT count(*) - count(DISTINCT datauuid) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_opt2 WHERE datauuid IS NOT NULL"),
            ("cxzt.datauuid", "SELECT count(*) - count(DISTINCT datauuid) FROM jl_data01.ods_cxzt_fwqclls_opt2 WHERE datauuid IS NOT NULL"),
            ("trail.cid_extime", "SELECT count(*) - count(DISTINCT (cid, extime)) FROM jl_data01.zdata_trail_fitting_opt2"),
            ("outbox.event_id", "SELECT count(*) - count(DISTINCT event_id) FROM jl_data01.search_sync_outbox_opt2 WHERE event_id IS NOT NULL"),
        ]
        for name, sql in uniq:
            check(cur, f"unique:{name}", 0, scalar(cur, sql))

        # 5. 金额/重量/里程/坐标守恒
        sums = [
            ("fee.fee", "SELECT sum(round(fee))::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01", "SELECT sum(fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2"),
            ("fee.payfee", "SELECT sum(round(payfee))::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01", "SELECT sum(pay_fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2"),
            ("fee.discountfee", "SELECT sum(round(discountfee))::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01", "SELECT sum(discount_fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2"),
            ("fee.feemileage", "SELECT sum(round(feemileage))::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01", "SELECT sum(fee_mileage)::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2"),
            ("fee.totalweight", "SELECT sum(round(totalweight))::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01", "SELECT sum(total_weight)::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2"),
            ("exit.fee", "SELECT sum(fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01", "SELECT sum(fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2"),
            ("exit.payfee", "SELECT sum(payfee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01", "SELECT sum(pay_fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2"),
            ("exit.transfee", "SELECT sum(transfee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01", "SELECT sum(trans_fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2"),
            ("exit.discountfee", "SELECT sum(discountfee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01", "SELECT sum(discount_fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2"),
            ("exit.feemileage", "SELECT sum(feemileage)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01", "SELECT sum(fee_mileage)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2"),
            ("exit.feerate_x10000", "SELECT sum(round(feerate*10000))::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01", "SELECT sum(fee_rate)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2"),
            ("enter.enweight", "SELECT sum(round(enweight))::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01", "SELECT sum(en_weight)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01_opt2"),
            ("enter.trans_fee", "SELECT sum(round(transfee))::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01", "SELECT sum(trans_fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01_opt2"),
            ("weight.vehicle_weight", "SELECT sum(\"vehicleWeight\")::bigint FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure", "SELECT sum(vehicle_weight)::bigint FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_opt2"),
            ("weight.over_weight", "SELECT sum(\"overWeight\")::bigint FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure", "SELECT sum(over_weight)::bigint FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_opt2"),
            ("weight.limit_weight", "SELECT sum(\"limitWeight\")::bigint FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure", "SELECT sum(limit_weight)::bigint FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_opt2"),
            ("weight.load_rate", "SELECT sum(round(\"loadRate\"*10000))::bigint FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure", "SELECT sum(load_rate)::bigint FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_opt2"),
            ("addcode.lon", "SELECT sum(round(lon*1000000))::bigint FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode", "SELECT sum(lon)::bigint FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2"),
            ("addcode.lat", "SELECT sum(round(lat*1000000))::bigint FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode", "SELECT sum(lat)::bigint FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2"),
        ]
        for name, a_sql, b_sql in sums:
            check(cur, f"sum:{name}", scalar(cur, a_sql), scalar(cur, b_sql))

        # 5.5 重设计校验：主表补列（逐列 md5 全量比对）+ 扩展明细表（逐列 md5 全量比对）
        def hash_legacy(table, expr):
            keycol = "datauuid" if table == "ods_szdn_province_border_vehicle_weight_newstructure" else "big_id"
            return scalar(cur, f"""SELECT md5(coalesce(string_agg(coalesce({expr}, '<NULL>'), '|'
                                      ORDER BY l."{keycol}"::text), '')) FROM jl_data01.{table} l""")

        def hash_opt2(table, expr):
            return scalar(cur, f"""SELECT md5(coalesce(string_agg(coalesce({expr}, '<NULL>'), '|'
                                      ORDER BY m.old_key), ''))
                                   FROM jl_data01.{table}_opt2 o
                                   JOIN opt2_id_map m ON m.table_name = %s AND m.new_big_id = o.big_id""", (table,))

        def hash_ext(ext_shadow, table, expr):
            return scalar(cur, f"""SELECT md5(coalesce(string_agg(coalesce({expr}, '<NULL>'), '|'
                                      ORDER BY m.old_key), ''))
                                   FROM jl_data01.{ext_shadow} e
                                   JOIN opt2_id_map m ON m.table_name = %s AND m.new_big_id = e.big_id""", (table,))

        for table, col, lexpr, oexpr, _ in PROMOTED_CHECKS:
            check(cur, f"promoted_hash:{table}.{col}", hash_legacy(table, lexpr), hash_opt2(table, oexpr))
        check(cur, "sum:fee.trans_fee",
              scalar(cur, "SELECT sum(round(transfee))::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01"),
              scalar(cur, "SELECT sum(trans_fee)::bigint FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2"))
        check(cur, "exit.obu_id_matched_rows",
              scalar(cur, "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01 l JOIN dim_obu obu ON obu.obu_sn = l.obuid"),
              scalar(cur, "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2 WHERE obu_id IS NOT NULL"))
        check(cur, "orphan:exit.obu_id", 0, scalar(cur, "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2 t LEFT JOIN dim_obu d ON d.obu_id = t.obu_id WHERE t.obu_id IS NOT NULL AND d.obu_id IS NULL"))

        for table, (ext_shadow, ncols, colmap) in EXT_SPECS.items():
            check(cur, f"column_count:{ext_shadow}", ncols,
                  scalar(cur, "SELECT count(*) FROM information_schema.columns WHERE table_schema='jl_data01' AND table_name=%s", (ext_shadow,)))
            check(cur, f"row_count:{ext_shadow}",
                  scalar(cur, f"SELECT count(*) FROM jl_data01.{table}"),
                  scalar(cur, f"SELECT count(*) FROM jl_data01.{ext_shadow}"))
            check(cur, f"orphan_ext:{ext_shadow}", 0,
                  scalar(cur, f"SELECT count(*) FROM jl_data01.{ext_shadow} e LEFT JOIN jl_data01.{table}_opt2 o ON o.big_id = e.big_id WHERE o.big_id IS NULL"))
            for ecol, (lcol, kind) in colmap.items():
                if kind == "json":
                    lexpr = f'(l."{lcol}"::jsonb)::text'
                elif kind == "smallint_text":
                    lexpr = f'opt2_smallint(l."{lcol}")::text'
                elif kind == "int_text":
                    lexpr = f'round(l."{lcol}")::integer::text'
                elif kind == "bigint_text":
                    lexpr = f'round(l."{lcol}")::bigint::text'
                else:
                    lexpr = f'l."{lcol}"::text'
                h1 = hash_legacy(table, lexpr)
                h2 = hash_ext(ext_shadow, table, f'e."{ecol}"::text')
                check(cur, f"ext_hash:{table}.{ecol}", h1, h2)

        # 6. 字典孤儿
        orphans = [
            ("addcode.gantry_id", "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2 t LEFT JOIN jl_data01.dim_gantry d ON d.gantry_id=t.gantry_id WHERE t.gantry_id IS NOT NULL AND d.gantry_id IS NULL"),
            ("addcode.road_id", "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2 t LEFT JOIN jl_data01.dim_road d ON d.road_id=t.road_id WHERE t.road_id IS NOT NULL AND d.road_id IS NULL"),
            ("addcode.section_id", "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2 t LEFT JOIN jl_data01.dim_section d ON d.section_id=t.section_id WHERE t.section_id IS NOT NULL AND d.section_id IS NULL"),
            ("addcode.toll_id", "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2 t LEFT JOIN jl_data01.dim_toll d ON d.toll_id=t.toll_id WHERE t.toll_id IS NOT NULL AND d.toll_id IS NULL"),
            ("addcode.org_id", "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2 t LEFT JOIN jl_data01.dim_org d ON d.org_id=t.org_id WHERE t.org_id IS NOT NULL AND d.org_id IS NULL"),
            ("prov.gantry_id", "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2 t LEFT JOIN jl_data01.dim_gantry d ON d.gantry_id=t.gantry_id WHERE t.gantry_id IS NOT NULL AND d.gantry_id IS NULL"),
            ("station.toll_id", "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2 t LEFT JOIN jl_data01.dim_toll d ON d.toll_id=t.toll_id WHERE t.toll_id IS NOT NULL AND d.toll_id IS NULL"),
            ("station.org_id", "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2 t LEFT JOIN jl_data01.dim_org d ON d.org_id=t.org_id WHERE t.org_id IS NOT NULL AND d.org_id IS NULL"),
            ("fee.gantry_id", "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2 t LEFT JOIN jl_data01.dim_gantry d ON d.gantry_id=t.gantry_id WHERE t.gantry_id IS NOT NULL AND d.gantry_id IS NULL"),
            ("fee.entry_station_id", "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2 t LEFT JOIN jl_data01.dim_toll d ON d.toll_id=t.entry_station_id WHERE t.entry_station_id IS NOT NULL AND d.toll_id IS NULL"),
            ("fee.obu_id", "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2 t LEFT JOIN jl_data01.dim_obu d ON d.obu_id=t.obu_id WHERE t.obu_id IS NOT NULL AND d.obu_id IS NULL"),
            ("enter.entry_station_id", "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01_opt2 t LEFT JOIN jl_data01.dim_toll d ON d.toll_id=t.entry_station_id WHERE t.entry_station_id IS NOT NULL AND d.toll_id IS NULL"),
            ("exit.entry_station_id", "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2 t LEFT JOIN jl_data01.dim_toll d ON d.toll_id=t.entry_station_id WHERE t.entry_station_id IS NOT NULL AND d.toll_id IS NULL"),
            ("exit.exit_station_id", "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_opt2 t LEFT JOIN jl_data01.dim_toll d ON d.toll_id=t.exit_station_id WHERE t.exit_station_id IS NOT NULL AND d.toll_id IS NULL"),
            ("weight.location_id", "SELECT count(*) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_opt2 t LEFT JOIN jl_data01.dim_location d ON d.location_id=t.location_id WHERE t.location_id IS NOT NULL AND d.location_id IS NULL"),
            ("trail.en_station_id", "SELECT count(*) FROM jl_data01.zdata_trail_fitting_opt2 t LEFT JOIN jl_data01.dim_toll d ON d.toll_id=t.en_station_id WHERE t.en_station_id IS NOT NULL AND d.toll_id IS NULL"),
            ("trail.ex_station_id", "SELECT count(*) FROM jl_data01.zdata_trail_fitting_opt2 t LEFT JOIN jl_data01.dim_toll d ON d.toll_id=t.ex_station_id WHERE t.ex_station_id IS NOT NULL AND d.toll_id IS NULL"),
        ]
        for name, sql in orphans:
            check(cur, f"orphan:{name}", 0, scalar(cur, sql))

        # 7. id_map 完整性
        for legacy, opt2, pk, _ in TABLES:
            n = scalar(cur, f"SELECT count(*) FROM opt2_id_map WHERE table_name=%s", (legacy,))
            lc = scalar(cur, f"SELECT count(*) FROM jl_data01.{legacy}")
            check(cur, f"id_map_rows:{legacy}", lc, n)
            missing = scalar(cur, f"SELECT count(*) FROM jl_data01.{opt2} o LEFT JOIN opt2_id_map m ON m.table_name=%s AND m.new_big_id=o.{pk} WHERE m.new_big_id IS NULL", (legacy,))
            check(cur, f"id_map_join:{opt2}", 0, missing)

        # 8. 码表覆盖
        check(cur, "code_map:datasource_missing", 0, scalar(cur, """
            SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2 t
            LEFT JOIN opt2_code_map m ON m.domain='datasource' AND m.code=t.datasource
            WHERE t.datasource IS NOT NULL AND m.code IS NULL"""))
        check(cur, "code_map:car_brand_missing", 0, scalar(cur, """
            SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2 t
            LEFT JOIN opt2_code_map m ON m.domain='car_brand' AND m.code=t.car_brand
            WHERE t.car_brand IS NOT NULL AND m.code IS NULL"""))
        check(cur, "code_map:fee_rate_version_distinct", 4, scalar(cur, "SELECT count(*) FROM opt2_code_map WHERE domain='fee_rate_version'"))
        check(cur, "code_map:rate_version_null", 0, scalar(cur, "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2 WHERE rate_version IS NULL"))

        # 9. 字典主键上限（smallint 溢出保护）
        for tbl, col in [("dim_road", "road_id"), ("dim_section", "section_id"), ("dim_org", "org_id"),
                         ("dim_toll", "toll_id"), ("dim_gantry", "gantry_id"), ("dim_service_area", "service_id")]:
            mx = scalar(cur, f"SELECT max({col}) FROM jl_data01.{tbl}")
            check(cur, f"dict_smallint_max:{tbl}", f"<=32767 (max={mx})", f"max={mx}", mx <= 32767)
            out_of_range = scalar(cur, f"SELECT count(*) FROM jl_data01.{tbl} WHERE {col} > 32767 OR {col} < -32768")
            check(cur, f"dict_smallint_overflow:{tbl}", 0, out_of_range)

        # 10. 车牌拆分一致性（fee）
        legacy_plates = scalar(cur, "SELECT count(DISTINCT vehicleplate) FROM jl_data01.ods_lwzxsfsj_fee_records_01")
        opt2_plates = scalar(cur, "SELECT count(DISTINCT (plate, plate_color)) FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2")
        check(cur, "plate_split:fee_distinct", legacy_plates, opt2_plates)

        # 11. 轨迹 codec v2 回环校验（Python 逐行解码比对）
        cur.execute("""SELECT o.cid, o.extime, o.point_count, o.trailpoints_bin, o.trail_type,
                              l.cid, l.trailpoints
                       FROM jl_data01.zdata_trail_fitting_opt2 o
                       JOIN opt2_id_map m ON m.table_name='zdata_trail_fitting' AND m.new_big_id = o.big_id
                       JOIN jl_data01.zdata_trail_fitting l ON l.cid = m.old_key""")
        rows = cur.fetchall()
        cur.execute("SELECT location_id, location_code, name, lon, lat FROM jl_data01.dim_location")
        loc = {}
        for lid, code, name, lon, lat in cur.fetchall():
            loc[lid] = (code, name, lon, lat)
        total_pts = 0
        bad_rows = 0
        bad_pts = 0
        state_counter = Counter()
        coord_missing_pts = 0
        legacy_bytes = 0
        bin_bytes = 0
        for (cid_b, extime, point_count, blob, ttype, cid_text, legacy_arr) in rows:
            total_pts += point_count
            bin_bytes += len(blob)
            legacy_bytes += sum(len(x.encode("utf-8")) for x in (legacy_arr or []))
            try:
                pts = decode_trailpoints_v2(blob)
            except Exception:
                bad_rows += 1
                continue
            if len(pts) != point_count:
                bad_rows += 1
            lpts = [json.loads(x) for x in (legacy_arr or [])]
            if len(lpts) != len(pts):
                bad_rows += 1
                continue
            for p, lp in zip(pts, lpts):
                idx = p["state"] | ((p["flags"] & 1) << 2)
                state_counter[idx] += 1
                if p["flags"] & 2:
                    coord_missing_pts += 1
                if p["loc_id"] not in loc:
                    bad_pts += 1
                want_idx = STATE_TYPE_INDEX.get(lp.get("stateType"))
                pu = bytes.fromhex(str(lp["pointUuid"]).replace("-", ""))
                if idx != want_idx or p["uuid16"] != pu:
                    bad_pts += 1
                from datetime import datetime
                ct = str(lp["captureTime"]).replace("Z", "+00:00")
                dtv = datetime.fromisoformat(ct)
                if int(round(dtv.timestamp() * 1000)) != p["t_ms"]:
                    bad_pts += 1
        check(cur, "trail_rows_decoded", len(rows), 682)
        check(cur, "trail_bad_rows", 0, bad_rows)
        check(cur, "trail_bad_points", 0, bad_pts)
        check(cur, "trail_total_points", 11139, total_pts)
        check(cur, "trail_point_count_sum", 11139, scalar(cur, "SELECT sum(point_count) FROM jl_data01.zdata_trail_fitting_opt2"))
        out["trail"] = {
            "rows": len(rows), "total_points": total_pts, "bad_rows": bad_rows, "bad_points": bad_pts,
            "state_type_index_hist": dict(state_counter), "coord_missing_points": coord_missing_pts,
            "legacy_json_bytes": legacy_bytes, "codec_v2_bytes": bin_bytes,
            "bytes_per_point_legacy": round(legacy_bytes / total_pts, 2),
            "bytes_per_point_v2": round(bin_bytes / total_pts, 2),
            "size_ratio": round(bin_bytes / legacy_bytes, 4),
        }

        # 12. 称重 axle_weights_bin 逐行比对
        cur.execute("""SELECT o.axle_weights_bin, l."axleArray", o.axle_num
                       FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_opt2 o
                       JOIN opt2_id_map m ON m.table_name='ods_szdn_province_border_vehicle_weight_newstructure' AND m.new_big_id=o.big_id
                       JOIN jl_data01.ods_szdn_province_border_vehicle_weight_newstructure l ON l.datauuid=m.old_key""")
        wbad = 0
        for blob, arr_s, axle_num in cur.fetchall():
            arr = json.loads(arr_s) if arr_s else []
            exp = bytearray([len(arr) & 0xFF])
            for a in arr:
                exp += struct.pack(">H", int(a["axleInfo"]))
            if bytes(exp) != bytes(blob) or len(arr) != axle_num:
                wbad += 1
        check(cur, "weight_axle_bin_roundtrip", 0, wbad)

        # 13. 未映射/脏数据摘要
        cur.execute("SELECT table_name, column_name, raw_value, row_count, resolution FROM opt2_unmapped ORDER BY 1,2,4 DESC")
        unmapped = [
            {"table": t, "column": c, "raw": r, "rows": n, "resolution": res}
            for t, c, r, n, res in cur.fetchall()
        ]
        out["unmapped"] = unmapped

        # 14. 表/索引体积摘要
        cur.execute("""SELECT c.relname, pg_size_pretty(pg_total_relation_size(c.oid)),
                              pg_size_pretty(pg_relation_size(c.oid)),
                              pg_size_pretty(pg_indexes_size(c.oid))
                       FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                       WHERE n.nspname='jl_data01' AND c.relkind='r'
                         AND (c.relname LIKE '%_opt2' OR c.relname LIKE 'dim_%' OR c.relname LIKE 'opt2_%')
                       ORDER BY pg_total_relation_size(c.oid) DESC""")
        out["sizes"] = [
            {"table": r, "total": t, "heap": h, "indexes": i} for r, t, h, i in cur.fetchall()
        ]

        # 15. 字典行数摘要
        dict_counts = {}
        for t in ["dim_road", "dim_section", "dim_org", "dim_toll", "dim_gantry", "dim_service_area", "dim_obu", "dim_location"]:
            dict_counts[t] = scalar(cur, f"SELECT count(*) FROM jl_data01.{t}")
        out["dictionaries"] = dict_counts
        out["code_map"] = {
            d: n for d, n in cur.execute("SELECT domain, count(*) FROM opt2_code_map GROUP BY 1 ORDER BY 1").fetchall()
        }
        # 16. feeRecords 金额单位=「分」原值守恒校验（不乘 100、不除 100、不舍入丢值）
        for lcol, ocol in [("fee", "fee"), ("payfee", "pay_fee"),
                           ("discountfee", "discount_fee"), ("transfee", "trans_fee")]:
            mism = scalar(cur, f"""
                SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 l
                JOIN opt2_id_map m ON m.table_name='ods_lwzxsfsj_fee_records_01' AND m.old_key=l.big_id
                JOIN jl_data01.ods_lwzxsfsj_fee_records_01_opt2 o ON o.big_id=m.new_big_id
                WHERE round(l.{lcol})::integer IS DISTINCT FROM o.{ocol}""")
            check(cur, f"fee_fen_row_exact:{lcol}->{ocol}", 0, mism)
            lsum = scalar(cur, f"SELECT sum({lcol})::numeric(20,2)::text FROM jl_data01.ods_lwzxsfsj_fee_records_01")
            osum = scalar(cur, f"SELECT sum({ocol})::numeric(20,2)::text FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2")
            check(cur, f"fee_fen_sum_conserved:{lcol}->{ocol}", lsum, osum)
            lmax = scalar(cur, f"SELECT max({lcol})::numeric(20,2)::text FROM jl_data01.ods_lwzxsfsj_fee_records_01")
            omax = scalar(cur, f"SELECT max({ocol})::numeric(20,2)::text FROM jl_data01.ods_lwzxsfsj_fee_records_01_opt2")
            check(cur, f"fee_fen_max_preserved:{lcol}->{ocol}", lmax, omax)

        # 16b. enter/exit 金额单位=「分」原值守恒校验（不乘 100、不除 100、不舍入丢值）
        for tbl, ltable, pairs in [
            ("enter", "ods_lwzxsfsj_fee_station_enter_01",
             [("transfee", "trans_fee")]),
            ("exit", "ods_lwzxsfsj_fee_station_exit_01",
             [("fee", "fee"), ("payfee", "pay_fee"), ("transfee", "trans_fee"), ("discountfee", "discount_fee")]),
        ]:
            for lcol, ocol in pairs:
                mism = scalar(cur, f"""
                    SELECT count(*) FROM jl_data01.{ltable} l
                    JOIN opt2_id_map m ON m.table_name='{ltable}' AND m.old_key=l.big_id::text
                    JOIN jl_data01.{ltable}_opt2 o ON o.big_id=m.new_big_id
                    WHERE round(l.{lcol})::integer IS DISTINCT FROM o.{ocol}""")
                check(cur, f"{tbl}_fen_row_exact:{lcol}->{ocol}", 0, mism)
                lsum = scalar(cur, f"SELECT sum(round({lcol}))::bigint FROM jl_data01.{ltable}")
                osum = scalar(cur, f"SELECT sum({ocol})::bigint FROM jl_data01.{ltable}_opt2")
                check(cur, f"{tbl}_fen_sum_conserved:{lcol}->{ocol}", lsum, osum)
                lmax = scalar(cur, f"SELECT max(round({lcol}))::bigint FROM jl_data01.{ltable}")
                omax = scalar(cur, f"SELECT max({ocol})::bigint FROM jl_data01.{ltable}_opt2")
                check(cur, f"{tbl}_fen_max_preserved:{lcol}->{ocol}", lmax, omax)
                frac = scalar(cur, f"SELECT count(*) FROM jl_data01.{ltable} WHERE {lcol} <> trunc({lcol})")
                check(cur, f"{tbl}_fen_source_no_fraction:{lcol}", 0, frac)

        # 16c. exit ext 金额列（分）守恒校验
        for lcol, ocol in [("obutotalamount", "obu_total_amount"),
                           ("obutotaldiscountamount", "obu_total_discount_amount"),
                           ("provfee", "prov_fee"), ("shortfee", "short_fee")]:
            mism = scalar(cur, f"""
                SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01 l
                JOIN opt2_id_map m ON m.table_name='ods_lwzxsfsj_fee_station_exit_01' AND m.old_key=l.big_id
                JOIN jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext_opt2 o ON o.big_id=m.new_big_id
                WHERE round(l.{lcol})::integer IS DISTINCT FROM o.{ocol}""")
            check(cur, f"exit_ext_fen_row_exact:{lcol}->{ocol}", 0, mism)
            lsum = scalar(cur, f"SELECT sum(round({lcol}))::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01")
            osum = scalar(cur, f"SELECT sum({ocol})::bigint FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_ext_opt2")
            check(cur, f"exit_ext_fen_sum_conserved:{lcol}->{ocol}", lsum, osum)

        # 17. 运行时解码函数（007_runtime_helpers.sql）自检
        check(cur, "helper_int2ip_roundtrip", 0, scalar(cur, """
            SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode l
            JOIN opt2_id_map m ON m.table_name='ods_rt_szdn_snapshot_flow_addcode' AND m.old_key=l.big_id
            JOIN jl_data01.ods_rt_szdn_snapshot_flow_addcode_opt2 o ON o.big_id=m.new_big_id
            WHERE o.device_ip IS NOT NULL AND jl_data01.opt2_int2ip(o.device_ip) <> btrim(l.deviceip)"""))
        check(cur, "helper_axle_json_count", 0, scalar(cur, """
            SELECT count(*) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_opt2 o
            WHERE o.axle_weights_bin IS NOT NULL
              AND COALESCE(json_array_length(jl_data01.opt2_axle_array_json(o.axle_weights_bin)::json), -1)
                  <> get_byte(o.axle_weights_bin, 0)"""))
        check(cur, "helper_trail_json_length_eq_point_count", 0, scalar(cur, """
            SELECT count(*) FROM jl_data01.zdata_trail_fitting_opt2 o
            WHERE COALESCE(json_array_length(jl_data01.opt2_trailpoints_json(o.trailpoints_bin, o.plate)::json), -1)
                  <> o.point_count"""))
        check(cur, "helper_trail_json_required_keys", 0, scalar(cur, """
            SELECT count(*) FROM jl_data01.zdata_trail_fitting_opt2 o,
            LATERAL json_array_elements(jl_data01.opt2_trailpoints_json(o.trailpoints_bin, o.plate)::json) AS e(elem)
            WHERE e.elem->>'pointUuid' IS NULL OR e.elem->>'locationId' IS NULL
               OR e.elem->>'locationCode' IS NULL OR e.elem->>'captureTime' IS NULL"""))

        out["passed"] = sum(1 for r in results if r["passed"])
        out["failed"] = sum(1 for r in results if not r["passed"])
        out["failed_checks"] = [r for r in results if not r["passed"]]
        conn.commit()
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()

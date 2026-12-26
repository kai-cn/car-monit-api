/*
 * @description 39 号设计 4 张 1:1 扩展表的列映射（opt2 ext 列名 -> legacy payload 字段名）。
 *              由 docs/flink/39-opt2省略与疑似遗漏字段重设计.md §4 对照表生成，覆盖 110 个扩展业务列。
 * @author WorkBuddy AI
 * @date 2026-12-26
 */
package com.ruoyi.flink.common.jdbc;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;

/** opt2 扩展表列映射。 */
public final class Opt2ExtMappings {

    private Opt2ExtMappings() {
    }

    public static final Map<String, Map<String, String>> EXT_SOURCES;

    static {
        Map<String, Map<String, String>> all = new LinkedHashMap<String, Map<String, String>>();
        all.put("ods_rt_szdn_snapshot_flow_provcapture_addcode_ext", cols(
                "extend_attribute", "extendattribute", "plate_image_width", "plateimagewidth", "attached", "attached", "side_image_width", "sideimagewidth",
                "plate_image_height", "plateimageheight", "head_image_height", "headimageheight", "side_image_height", "sideimageheight", "head_image_width", "headimagewidth"));
        all.put("ods_lwzxsfsj_fee_records_01_ext", cols(
                "algorithm_identifier", "algorithmidentifier", "antenna_id", "antennaid", "balance_after", "balanceafter", "balance_before", "balancebefore",
                "card_fee_sum_after", "cardfeesumafter", "card_fee_sum_before", "cardfeesumbefore", "computer_order", "computerorder", "consume_time", "consumetime",
                "cpu_card_id", "cpucardid", "cpu_card_type", "cpucardtype", "cpu_end_date", "cpuenddate", "cpu_issue_id", "cpuissueid",
                "cpu_net_id", "cpunetid", "cpu_start_date", "cpustartdate", "cpu_version", "cpuversion", "discount_fee_group", "discountfeegroup",
                "fee_calc_result", "feecalcresult", "fee_calc_special", "feecalcspecial", "fee_calc_specials", "feecalcspecials", "fee_group", "feegroup",
                "fee_info1", "feeinfo1", "fee_info2", "feeinfo2", "fee_info3", "feeinfo3", "fee_prov_begin_hex", "feeprovbeginhex",
                "fee_spare1", "feespare1", "fee_spare2", "feespare2", "gantry_hex_opposite", "gantryhexopposite", "key_version", "keyversion",
                "last_gantry_hex", "lastgantryhex", "nocard_times_after", "nocardtimesafter", "nocard_times_before", "nocardtimesbefore", "obu_electrical", "obuelectrical",
                "obu_end_date", "obuenddate", "obu_fee_sum_after", "obufeesumafter", "obu_fee_sum_before", "obufeesumbefore", "obu_info_type_read", "obuinfotyperead",
                "obu_info_type_write", "obuinfotypewrite", "obu_issue_id", "obuissueid", "obu_last_gantry_hex", "obulastgantryhex", "obu_mileage_after", "obumileageafter",
                "obu_mileage_before", "obumileagebefore", "obu_pay_fee_sum_after", "obupayfeesumafter", "obu_pay_fee_sum_before", "obupayfeesumbefore", "obu_prov_fee_sum_after", "obuprovfeesumafter",
                "obu_prov_fee_sum_before", "obuprovfeesumbefore", "obu_prov_pay_fee_sum_after", "obuprovpayfeesumafter", "obu_prov_pay_fee_sum_before", "obuprovpayfeesumbefore", "obu_prov_trade_succ_num_after", "obuprovtradesuccnumafter",
                "obu_prov_trade_succ_num_before", "obuprovtradesuccnumbefore", "obu_sign", "obusign", "obu_start_date", "obustartdate", "obu_state", "obustate",
                "obu_total_trade_succ_num_after", "obutotaltradesuccnumafter", "obu_total_trade_succ_num_before", "obutotaltradesuccnumbefore", "obu_version", "obuversion", "pay_fee_group", "payfeegroup",
                "prov_min_fee", "provminfee", "province_num_after", "provincenumafter", "province_num_before", "provincenumbefore", "rate_compute", "ratecompute",
                "read_ciphertext_verify", "readciphertextverify", "tac", "tac", "toll_interval_id", "tollintervalid", "toll_interval_sign", "tollintervalsign",
                "trade_read_ciphertext", "tradereadciphertext", "trade_write_ciphertext", "tradewriteciphertext", "trans_no", "transno", "vehicle_height", "vehiclehight",
                "vehicle_length", "vehiclelength", "vehicle_seat", "vehicleseat", "vehicle_sign", "vehiclesign", "vehicle_user_type", "vehicleusertype",
                "vehicle_width", "vehiclewidth", "verify_code", "verifycode"));
        all.put("ods_lwzxsfsj_fee_station_enter_01_ext", cols(
                "card_id", "cardid", "electrical_percentage", "electricalpercentage", "special_type", "specialtype", "tac", "tac",
                "vcount", "vcount", "vehicle_sign", "vehiclesign", "vehicle_sign_id", "vehiclesignid"));
        all.put("ods_lwzxsfsj_fee_station_exit_01_ext", cols(
                "actual_fee_class", "actualfeeclass", "electrical_percentage", "electricalpercentage", "en_vehicle_class", "envehicleclass", "fee_board_play", "feeboardplay",
                "identification", "identification", "media_no", "mediano", "no_card_count", "nocardcount", "obu_sign", "obusign",
                "obu_total_amount", "obutotalamount", "obu_total_discount_amount", "obutotaldiscountamount", "pay_card_id", "paycardid", "pay_type", "paytype",
                "prov_fee", "provfee", "short_fee", "shortfee", "short_fee_mileage", "shortfeemileage", "spc_rate_version", "spcrateversion",
                "special_type", "specialtype", "split_province", "splitprovince", "tac", "tac", "vehicle_sign", "vehiclesign",
                "vehicle_sign_id", "vehiclesignid"));
        EXT_SOURCES = Collections.unmodifiableMap(all);
    }

    private static Map<String, String> cols(String... kv) {
        Map<String, String> m = new LinkedHashMap<String, String>();
        for (int i = 0; i + 1 < kv.length; i += 2) {
            m.put(kv[i], kv[i + 1]);
        }
        return Collections.unmodifiableMap(m);
    }
}

/*
 * @description opt2 4 张 1:1 扩展表的造数填充器。
 *              扩展表（39 号设计）承载 legacy 报文里那些低频/长尾字段（OBU 累计值、CPU 卡信息、
 *              密文校验、车辆尺寸等）。Kafka 实时链路里这些字段来自真实报文；
 *              批量造数时 legacy payload 并不产出它们，若直接走 Opt2OdsMapper 会得到
 *              「全空 → 不写 ext 行」，ext 表永远是 0 行，无法验证 1:1 扩展链路与查询性能。
 *
 *              本类按 big_id 做确定性哈希，为 4 张 ext 表的全部业务列生成**稳定、可复现、
 *              语义自洽**的值（累计值 before/after 与主表 fee/pay_fee/fee_mileage 对齐，
 *              smallint 列不越界），保证每次造数同一 big_id 得到同一行。
 * @author WorkBuddy AI
 * @date 2026-12-26
 */
package com.ruoyi.flink.simulator.bulk;

import com.ruoyi.flink.common.jdbc.Payload;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * opt2 ext 表确定性造数填充器。
 */
public final class Opt2ExtFiller {

    private static final String FEE_EXT = "ods_lwzxsfsj_fee_records_01_ext";
    private static final String ENTER_EXT = "ods_lwzxsfsj_fee_station_enter_01_ext";
    private static final String EXIT_EXT = "ods_lwzxsfsj_fee_station_exit_01_ext";
    private static final String PROV_EXT = "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext";

    private Opt2ExtFiller() {
    }

    /** 需要 ext 行的来源表 → ext 表名。 */
    public static boolean hasExt(String extTable) {
        return FEE_EXT.equals(extTable) || ENTER_EXT.equals(extTable)
                || EXIT_EXT.equals(extTable) || PROV_EXT.equals(extTable);
    }

    /**
     * 生成一行 ext 列值。
     *
     * @param extTable ext 表名
     * @param bigId    与主表一致的主键
     * @param main     已映射的 opt2 主表行（列名小写），用于让累计值/金额与主表自洽
     * @return 列名 → 值（含 big_id；未知表返回仅含 big_id 的 map）
     */
    public static Map<String, Object> fill(String extTable, long bigId, Map<String, Object> main) {
        Map<String, Object> out = new LinkedHashMap<String, Object>();
        out.put("big_id", bigId);
        long h = mix(bigId);
        if (FEE_EXT.equals(extTable)) {
            fillFeeExt(out, h, main);
        } else if (ENTER_EXT.equals(extTable)) {
            fillEnterExt(out, h, main);
        } else if (EXIT_EXT.equals(extTable)) {
            fillExitExt(out, h, main);
        } else if (PROV_EXT.equals(extTable)) {
            fillProvExt(out, h, main);
        }
        return out;
    }

    /**
     * 直接把一行 ext 列值写入可复用的 {@link Payload}。
     *
     * <p>批量造数热路径用它替代「fill() 新建 LinkedHashMap → writeRow 再逐列拷贝」，
     * 每行省掉 75 个 LinkedHashMap.Node 与 75 次哈希写入。</p>
     */
    public static void fillInto(Payload out, String extTable, long bigId, Map<String, Object> main) {
        out.put("big_id", bigId);
        long h = mix(bigId);
        if (FEE_EXT.equals(extTable)) {
            fillFeeExt(out, h, main);
        } else if (ENTER_EXT.equals(extTable)) {
            fillEnterExt(out, h, main);
        } else if (EXIT_EXT.equals(extTable)) {
            fillExitExt(out, h, main);
        } else if (PROV_EXT.equals(extTable)) {
            fillProvExt(out, h, main);
        }
    }

    private static void fillFeeExt(Map<String, Object> out, long h, Map<String, Object> main) {
        int fee = intOf(main.get("fee"), 100);
        int payFee = intOf(main.get("pay_fee"), fee - fee / 20);
        int mileage = intOf(main.get("fee_mileage"), 1000);
        int gantryId = intOf(main.get("gantry_id"), 1);
        int vehicleType = intOf(main.get("vehicle_type"), 1);
        int axleCount = intOf(main.get("axle_count"), 2);
        String transtime = textOf(main.get("transtime"));
        String transtimeT = transtime.indexOf(' ') < 0 ? transtime : transtime.replace(' ', 'T');

        long balanceBefore = 2_000_000_000L - (positive(h) % 100_000_000L);
        out.put("algorithm_identifier", 1);
        out.put("antenna_id", 1);
        out.put("balance_before", balanceBefore);
        out.put("balance_after", balanceBefore - payFee);
        out.put("card_fee_sum_before", 0L);
        out.put("card_fee_sum_after", (long) fee);
        out.put("computer_order", 1 + (int) ((h >>> 8) % 4));
        out.put("consume_time", 100 + (int) ((h >>> 12) % 900));
        out.put("cpu_card_id", digits(2053239300000000L + (positive(h) % 100_000_000L), 16));
        out.put("cpu_card_type", 1 + (int) ((h >>> 16) % 2));
        out.put("cpu_end_date", "20311014");
        out.put("cpu_issue_id", "江西");
        out.put("cpu_net_id", "3601");
        out.put("cpu_start_date", "20211014");
        out.put("cpu_version", "64");
        out.put("discount_fee_group", "0|12|7");
        out.put("fee_calc_result", 0);
        out.put("fee_calc_special", -1);
        out.put("fee_calc_specials", 0);
        out.put("fee_group", "0|234|126");
        out.put("fee_info1", "G:G003536" + digits(gantryId, 12)
                + "|T:" + transtimeT
                + "|ES:3601290F|ET:" + transtimeT
                + "|VT:" + vehicleType + "|AC:" + axleCount);
        out.put("fee_info2", "0|0|0");
        out.put("fee_info3", digits((positive(h) >>> 3) % 999_999L, 1));
        out.put("fee_prov_begin_hex", "000000");
        out.put("fee_spare1", "379");
        out.put("fee_spare2", "0");
        out.put("gantry_hex_opposite", "0");
        out.put("key_version", "0");
        out.put("last_gantry_hex", "000000");
        out.put("nocard_times_after", 0);
        out.put("nocard_times_before", 0);
        out.put("obu_electrical", 80 + (int) ((h >>> 20) % 20));
        out.put("obu_end_date", "20311014");
        out.put("obu_fee_sum_before", 0);
        out.put("obu_fee_sum_after", fee);
        out.put("obu_info_type_read", 0);
        out.put("obu_info_type_write", 0);
        out.put("obu_issue_id", "江西");
        out.put("obu_last_gantry_hex", "000000");
        out.put("obu_mileage_before", 0);
        out.put("obu_mileage_after", mileage);
        out.put("obu_pay_fee_sum_before", 0);
        out.put("obu_pay_fee_sum_after", payFee);
        out.put("obu_prov_fee_sum_before", 0);
        out.put("obu_prov_fee_sum_after", fee);
        out.put("obu_prov_pay_fee_sum_before", 0);
        out.put("obu_prov_pay_fee_sum_after", payFee);
        out.put("obu_prov_trade_succ_num_before", 0);
        out.put("obu_prov_trade_succ_num_after", 1);
        out.put("obu_sign", 0);
        out.put("obu_start_date", "20211014");
        out.put("obu_state", "00");
        out.put("obu_total_trade_succ_num_before", 0);
        out.put("obu_total_trade_succ_num_after", 1);
        out.put("obu_version", "64");
        out.put("pay_fee_group", "0|234|126");
        out.put("prov_min_fee", fee);
        out.put("province_num_before", 0);
        out.put("province_num_after", 1);
        out.put("rate_compute", 0);
        out.put("read_ciphertext_verify", 0);
        out.put("tac", hex8(h));
        out.put("toll_interval_id", String.valueOf((positive(h) >>> 5) % 1_000_000L));
        out.put("toll_interval_sign", "0");
        out.put("trade_read_ciphertext", hex16(h ^ 0x5A5A5A5AL));
        out.put("trade_write_ciphertext", hex16(h ^ 0xA5A5A5A5L));
        out.put("trans_no", digits((positive(h) >>> 7) % 100_000_000L, 8));
        out.put("vehicle_height", 1500 + (int) ((h >>> 24) % 1500));
        out.put("vehicle_length", 4000 + (int) ((h >>> 28) % 8000));
        out.put("vehicle_seat", "5");
        out.put("vehicle_sign", "0");
        out.put("vehicle_user_type", 0);
        out.put("vehicle_width", 1800 + (int) ((h >>> 32) % 600));
        out.put("verify_code", "1234567890ABCDEF12345678");
    }

    private static void fillEnterExt(Map<String, Object> out, long h, Map<String, Object> main) {
        out.put("card_id", hex16(h));
        out.put("electrical_percentage", 60 + (int) ((h >>> 4) % 40));
        out.put("special_type", (int) ((h >>> 9) % 2));
        out.put("tac", hex8(h ^ 0x12345678L));
        out.put("vcount", 1 + (int) ((h >>> 13) % 5));
        out.put("vehicle_sign", (int) ((h >>> 17) % 2));
        out.put("vehicle_sign_id", hex16(h ^ 0x77AA77AAL));
    }

    private static void fillExitExt(Map<String, Object> out, long h, Map<String, Object> main) {
        int fee = intOf(main.get("fee"), 100);
        int payFee = intOf(main.get("pay_fee"), fee - fee / 20);
        int mileage = intOf(main.get("fee_mileage"), 1000);
        int vehicleClass = intOf(main.get("vehicle_class"), 1);
        out.put("actual_fee_class", vehicleClass);
        out.put("electrical_percentage", 60 + (int) ((h >>> 4) % 40));
        out.put("en_vehicle_class", vehicleClass);
        out.put("fee_board_play", String.valueOf((h >>> 6) % 2));
        out.put("identification", "1");
        out.put("media_no", "E" + digits(positive(h) % 100_000_000L, 8));
        out.put("no_card_count", 0);
        out.put("obu_sign", 0);
        out.put("obu_total_amount", fee);
        out.put("obu_total_discount_amount", fee - payFee);
        out.put("pay_card_id", hex16(h ^ 0x11112222L));
        out.put("pay_type", 1);
        out.put("prov_fee", fee);
        out.put("short_fee", 0);
        out.put("short_fee_mileage", mileage);
        out.put("spc_rate_version", "2025.1");
        out.put("special_type", (int) ((h >>> 10) % 2));
        out.put("split_province", "[]");
        out.put("tac", hex8(h ^ 0x87654321L));
        out.put("vehicle_sign", (int) ((h >>> 14) % 2));
        out.put("vehicle_sign_id", hex16(h ^ 0x33334444L));
    }

    private static void fillProvExt(Map<String, Object> out, long h, Map<String, Object> main) {
        out.put("extend_attribute", "0");
        out.put("plate_image_width", 100 + (int) ((h >>> 2) % 200));
        out.put("plate_image_height", 30 + (int) ((h >>> 6) % 60));
        out.put("head_image_width", 800 + (int) ((h >>> 10) % 400));
        out.put("head_image_height", 400 + (int) ((h >>> 14) % 300));
        out.put("side_image_width", 800 + (int) ((h >>> 18) % 400));
        out.put("side_image_height", 400 + (int) ((h >>> 22) % 300));
        out.put("attached", "0");
    }

    // ------------------------------------------------------------------
    // 确定性哈希与格式化
    // ------------------------------------------------------------------

    /** SplitMix64：把 big_id 打散成均匀分布，避免低位规律导致字段取值周期性重复。 */
    static long mix(long z) {
        z = (z ^ (z >>> 30)) * 0xBF58476D1CE4E5B9L;
        z = (z ^ (z >>> 27)) * 0x94D049BB133111EBL;
        return z ^ (z >>> 31);
    }

    private static long positive(long v) {
        return v & 0x7FFFFFFFFFFFFFFFL;
    }

    private static int intOf(Object v, int fallback) {
        if (v instanceof Number) {
            return ((Number) v).intValue();
        }
        if (v != null) {
            try {
                return (int) Double.parseDouble(v.toString().trim());
            } catch (NumberFormatException ignored) {
                return fallback;
            }
        }
        return fallback;
    }

    private static String textOf(Object v) {
        return v == null ? "" : v.toString();
    }

    /** 定长十进制串（左补零）。 */
    private static String digits(long value, int width) {
        String s = Long.toString(value);
        int len = s.length();
        if (len >= width) {
            return s;
        }
        char[] c = new char[width];
        for (int i = 0; i < width - len; i++) {
            c[i] = '0';
        }
        s.getChars(0, len, c, width - len);
        return new String(c);
    }

    private static String hex16(long h) {
        return hexFixed(h & 0xFFFFFFFFFFFFL, 16);
    }

    private static String hex8(long h) {
        return hexFixed(h, 8);
    }

    /** 定长大写十六进制串（取低位，左补零）。 */
    private static String hexFixed(long value, int width) {
        char[] c = new char[width];
        for (int i = width - 1; i >= 0; i--) {
            int d = (int) (value & 0xFL);
            c[i] = (char) (d < 10 ? '0' + d : 'A' + d - 10);
            value >>>= 4;
        }
        return new String(c);
    }
}

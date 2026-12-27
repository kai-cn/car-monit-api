package com.ruoyi.flink.simulator.bulk;

import static org.assertj.core.api.Assertions.assertThat;

import com.ruoyi.flink.common.jdbc.Opt2ExtMappings;
import com.ruoyi.flink.common.jdbc.Payload;
import java.util.HashMap;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * opt2 扩展表造数填充器：列覆盖度、确定性与金额自洽。
 *
 * <p>ext 表 1:1 写入的硬前提是「每列都有值」——漏一列就会写 NULL，
 * 而 NULL 在业务上往往表示「无 OBU / 无卡」，会污染扩展字段的统计口径。</p>
 */
class Opt2ExtFillerTest {

    @Test
    void coversEveryExtBusinessColumn() {
        for (Map.Entry<String, Map<String, String>> entry : Opt2ExtMappings.EXT_SOURCES.entrySet()) {
            String extTable = entry.getKey();
            Map<String, Object> filled = Opt2ExtFiller.fill(extTable, 710000000000000123L, sampleMain());

            assertThat(Opt2ExtFiller.hasExt(extTable)).isTrue();
            assertThat(filled).containsKey("big_id");
            for (String column : entry.getValue().keySet()) {
                assertThat(filled.get(column))
                        .as("%s.%s 必须有值", extTable, column)
                        .isNotNull();
            }
        }
    }

    @Test
    void isDeterministicPerBigId() {
        Map<String, Object> first = Opt2ExtFiller.fill("ods_lwzxsfsj_fee_records_01_ext", 42L, sampleMain());
        Map<String, Object> second = Opt2ExtFiller.fill("ods_lwzxsfsj_fee_records_01_ext", 42L, sampleMain());
        Map<String, Object> other = Opt2ExtFiller.fill("ods_lwzxsfsj_fee_records_01_ext", 43L, sampleMain());

        assertThat(first).isEqualTo(second);
        assertThat(first.get("tac")).isNotEqualTo(other.get("tac"));
    }

    @Test
    void feeAccumulatorsAgreeWithMainRow() {
        Map<String, Object> main = sampleMain();
        Map<String, Object> ext = Opt2ExtFiller.fill("ods_lwzxsfsj_fee_records_01_ext", 99L, main);

        long before = ((Number) ext.get("balance_before")).longValue();
        long after = ((Number) ext.get("balance_after")).longValue();
        assertThat(before - after).isEqualTo(((Number) main.get("pay_fee")).longValue());
        assertThat(ext.get("obu_fee_sum_after")).isEqualTo(main.get("fee"));
        assertThat(ext.get("obu_pay_fee_sum_after")).isEqualTo(main.get("pay_fee"));
        assertThat(ext.get("obu_mileage_after")).isEqualTo(main.get("fee_mileage"));
        assertThat(((String) ext.get("fee_info1"))).contains("T:2025-09-01T08:00:00");
    }

    @Test
    void smallintColumnsStayInRange() {
        Map<String, Object> ext = Opt2ExtFiller.fill("ods_lwzxsfsj_fee_records_01_ext", Long.MAX_VALUE - 7, sampleMain());
        String[] smallints = {"algorithm_identifier", "antenna_id", "computer_order", "cpu_card_type",
                "fee_calc_result", "fee_calc_special", "fee_calc_specials", "nocard_times_after",
                "nocard_times_before", "obu_electrical", "obu_info_type_read", "obu_info_type_write",
                "obu_prov_trade_succ_num_before", "obu_prov_trade_succ_num_after", "obu_sign",
                "province_num_before", "province_num_after", "rate_compute", "read_ciphertext_verify",
                "vehicle_user_type"};
        for (String col : smallints) {
            int v = ((Number) ext.get(col)).intValue();
            assertThat(v).as(col).isBetween((int) Short.MIN_VALUE, (int) Short.MAX_VALUE);
        }
    }

    @Test
    void fastFillIntoMatchesFillColumnByColumn() {
        String extTable = "ods_lwzxsfsj_fee_records_01_ext";
        Map<String, Object> main = sampleMain();
        Map<String, Object> reference = Opt2ExtFiller.fill(extTable, 710000000000000123L, main);
        Payload fast = new Payload(extTable);
        Opt2ExtFiller.fillInto(fast, extTable, 710000000000000123L, main);
        for (Map.Entry<String, Object> e : reference.entrySet()) {
            assertThat(fast.get(e.getKey()))
                    .as("fillInto 列 %s 与通用路径一致", e.getKey())
                    .isEqualTo(e.getValue());
        }
        assertThat(fast.size()).isEqualTo(reference.size());
    }

    private static Map<String, Object> sampleMain() {
        Map<String, Object> main = new HashMap<String, Object>();
        main.put("big_id", 710000000000000123L);
        main.put("fee", 1500);
        main.put("pay_fee", 1425);
        main.put("fee_mileage", 2350);
        main.put("gantry_id", (short) 12);
        main.put("vehicle_type", (short) 3);
        main.put("vehicle_class", (short) 1);
        main.put("axle_count", (short) 2);
        main.put("transtime", "2025-09-01 08:00:00");
        main.put("plate", "赣A12345");
        return main;
    }
}

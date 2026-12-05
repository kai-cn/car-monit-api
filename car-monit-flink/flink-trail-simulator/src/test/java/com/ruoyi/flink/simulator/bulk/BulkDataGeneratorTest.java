package com.ruoyi.flink.simulator.bulk;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * {@code --table-rows} 解析的边界：别名/全名混用、空格、非法输入。
 *
 * <p>这个参数决定「门架 2 亿 + 轨迹 1000 万」这类真实比例能否一次跑对，
 * 解析错了会让某张表回落到默认值（少造一个数量级）而不报错，所以单独测。
 */
class BulkDataGeneratorTest {

    @Test
    void aliasesAreExpanded() {
        Map<String, Long> targets = BulkDataGenerator.parseTableTargets("gantry=200000000,trail=10000000");

        assertThat(targets).hasSize(2);
        assertThat(targets.get("ods_rt_szdn_snapshot_flow_addcode")).isEqualTo(200000000L);
        assertThat(targets.get("zdata_trail_fitting")).isEqualTo(10000000L);
    }

    @Test
    void fullTableNamesAndSpacesAreAccepted() {
        Map<String, Long> targets = BulkDataGenerator.parseTableTargets(
                " ods_lwzxsfsj_fee_records_01 = 8000000 , enter=10000000 ");

        assertThat(targets.get("ods_lwzxsfsj_fee_records_01")).isEqualTo(8000000L);
        assertThat(targets.get("ods_lwzxsfsj_fee_station_enter_01")).isEqualTo(10000000L);
    }

    @Test
    void blankSpecMeansNoOverride() {
        assertThat(BulkDataGenerator.parseTableTargets(null)).isEmpty();
        assertThat(BulkDataGenerator.parseTableTargets("  ")).isEmpty();
    }

    @Test
    void malformedSpecFailsFast() {
        assertThatThrownBy(() -> BulkDataGenerator.parseTableTargets("gantry"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("表名=行数");
        assertThatThrownBy(() -> BulkDataGenerator.parseTableTargets("gantry=abc"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("不是数字");
        assertThatThrownBy(() -> BulkDataGenerator.parseTableTargets("gantry=0"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("必须为正");
    }
}

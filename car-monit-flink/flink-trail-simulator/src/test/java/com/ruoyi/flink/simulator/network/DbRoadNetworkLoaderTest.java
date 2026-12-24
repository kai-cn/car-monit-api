/*
 * @description 真实字典路网加载器回归：桩号解析必须同时兼容真实门架（YK/ZK + 公里+米）、
 *              真实收费站/服务区（纯数字公里）与合成路网（YKxxx+yyy）。
 * @author WorkBuddy AI
 * @date 2026-12-24
 */
package com.ruoyi.flink.simulator.network;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class DbRoadNetworkLoaderTest {

    @Test
    void parsesRealAndSyntheticPileNumbers() {
        assertThat(DbRoadNetworkLoader.parseMileageKm("ZK1396+010", null)).isEqualTo(1396.010D);
        assertThat(DbRoadNetworkLoader.parseMileageKm("YK458+524", null)).isEqualTo(458.524D);
        assertThat(DbRoadNetworkLoader.parseMileageKm("K456+794", null)).isEqualTo(456.794D);
        assertThat(DbRoadNetworkLoader.parseMileageKm("456.773", null)).isEqualTo(456.773D);
        assertThat(DbRoadNetworkLoader.parseMileageKm("YK105+952", null)).isEqualTo(105.952D);
        assertThat(DbRoadNetworkLoader.parseMileageKm("1204.55005", null)).isEqualTo(1204.55005D);
    }

    @Test
    void fallsBackWhenPileMissing() {
        assertThat(DbRoadNetworkLoader.parseMileageKm(null, "12.5")).isEqualTo(12.5D);
        assertThat(DbRoadNetworkLoader.parseMileageKm("", "12.5")).isEqualTo(12.5D);
        assertThat(DbRoadNetworkLoader.parseMileageKm("bad", null)).isNull();
    }
}

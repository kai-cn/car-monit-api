/*
 * @description trailtype 判定回归测试。锁定现网两种口径的差异，避免后续把「跨省全程」误改回
 *              「仅看证据齐全」导致路段逃费查询全部落空（或反之）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;

class TrailTypePolicyTest {

    private static EnterExitInfo station(String id, String name, String time) {
        EnterExitInfo info = new EnterExitInfo();
        info.setStationId(id);
        info.setStationName(name);
        info.setTime(Instant.parse(time));
        return info;
    }

    @Test
    void completeInProvinceTripIsSectionTrip() {
        EnterExitInfo entry = station("G1517360580030", "江西宁都北站", "2025-10-01T10:00:00Z");
        EnterExitInfo exit = station("G0045360150030", "江西油田站", "2025-10-01T12:00:00Z");
        assertThat(TrailTypePolicy.evaluate(entry, exit, TrailTypePolicy.CROSS_PROVINCE, "36")).isEqualTo(1);
        assertThat(TrailTypePolicy.evaluate(entry, exit, TrailTypePolicy.COMPLETENESS, "36")).isEqualTo(1);
    }

    @Test
    void crossProvinceStationTripIsZeroUnderCrossProvincePolicy() {
        // 44 = 广东；出入口都齐全，但属于跨省全程，路段口径应为 0
        EnterExitInfo entry = station("G0035440150030", "广东华快黄埔站", "2025-10-01T10:00:00Z");
        EnterExitInfo exit = station("G0045360150030", "江西昌西南站", "2025-10-01T18:00:00Z");
        assertThat(TrailTypePolicy.evaluate(entry, exit, TrailTypePolicy.CROSS_PROVINCE, "36")).isEqualTo(0);
        // 只认「证据齐全」的口径仍为 1
        assertThat(TrailTypePolicy.evaluate(entry, exit, TrailTypePolicy.COMPLETENESS, "36")).isEqualTo(1);
    }

    @Test
    void boundaryGantryEndpointIsCrossProvince() {
        EnterExitInfo entry = station("G1517360580030", "江西宁都北站", "2025-10-01T10:00:00Z");
        EnterExitInfo exit = station("G0045360150030", "赣皖界塔岭站-溪头互通门架2", "2025-10-01T12:00:00Z");
        assertThat(TrailTypePolicy.evaluate(entry, exit, TrailTypePolicy.CROSS_PROVINCE, "36")).isEqualTo(0);
    }

    @Test
    void incompleteTripIsZero() {
        EnterExitInfo entry = station("G1517360580030", "江西宁都北站", "2025-10-01T10:00:00Z");
        assertThat(TrailTypePolicy.evaluate(entry, null, TrailTypePolicy.CROSS_PROVINCE, "36")).isEqualTo(0);
        assertThat(TrailTypePolicy.evaluate(entry, null, TrailTypePolicy.COMPLETENESS, "36")).isEqualTo(0);
    }

    @Test
    void exitBeforeEntryIsRejected() {
        EnterExitInfo entry = station("G1517360580030", "江西宁都北站", "2025-10-01T12:00:00Z");
        EnterExitInfo exit = station("G0045360150030", "江西油田站", "2025-10-01T10:00:00Z");
        assertThat(TrailTypePolicy.evaluate(entry, exit, TrailTypePolicy.COMPLETENESS, "36")).isEqualTo(0);
    }

    @Test
    void stationProvinceCodeUsesProductionLayout() {
        // 现网编码布局：1 位类型 + 4 位路线号 + 2 位省码 + 3 位机构 + 4 位序号，共 14 位。
        // 注意 G0044360150030 的省码是 36 而不是 44——0044 是路线号，容易被误读成「广东」。
        assertThat(StationCode.provinceCode("G1517360580030")).isEqualTo("36");
        assertThat(StationCode.provinceCode("G0045360150030")).isEqualTo("36");
        assertThat(StationCode.provinceCode("G6011360600010")).isEqualTo("36");
        assertThat(StationCode.provinceCode("S0046360380010")).isEqualTo("36");
        assertThat(StationCode.provinceCode("G0044360150030")).isEqualTo("36");
        // 真正的广东站：路线 0035 + 省码 44
        assertThat(StationCode.provinceCode("G0035440150030")).isEqualTo("44");
        assertThat(StationCode.provinceCode(null)).isNull();
        assertThat(StationCode.provinceCode("G1")).isNull();
    }

    @Test
    void emptyHomeProvinceSkipsProvinceCheck() {
        EnterExitInfo entry = station("G0035440150030", "广东华快黄埔站", "2025-10-01T10:00:00Z");
        EnterExitInfo exit = station("G0045360150030", "江西昌西南站", "2025-10-01T18:00:00Z");
        assertThat(TrailTypePolicy.evaluate(entry, exit, TrailTypePolicy.CROSS_PROVINCE, "")).isEqualTo(1);
    }
}

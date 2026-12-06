/*
 * @description 状态类型的「入口证据」语义测试。独立审核 B1：FEE_RECORD（卡口计费）
 *              虽被标记为 entryEvidence，但它是行程中途抓拍点，不能当「新行程起点」。
 *              聚合器二次入场切分必须用 isStandaloneEntrySignal()，这里把口径钉死，
 *              防止有人改回 isEntryEvidence() 导致正常行程被切成多个 cid。
 * @author deepseek-v4.1-flash
 * @date 2026-12-06
 */
package com.ruoyi.flink.common.enumtype;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class StateTypeTest {

    @Test
    void onlyFeeStationEnterIsStandaloneEntrySignal() {
        // 收费站入口流水：独立起点（不产生轨迹点，纯入口证据）
        assertThat(StateType.FEE_STATION_ENTER.isStandaloneEntrySignal()).isTrue();

        // 以下都是行程中途的抓拍/计费点，携带入口信息但不是新行程起点：
        // 若被当成新起点，一趟正常行程会被误切成多段（地图上瞬移/断裂）
        assertThat(StateType.FEE_RECORD.isStandaloneEntrySignal()).isFalse();
        assertThat(StateType.GANTRY_CAPTURE.isStandaloneEntrySignal()).isFalse();
        assertThat(StateType.STATION_CAPTURE.isStandaloneEntrySignal()).isFalse();
        assertThat(StateType.FEE_STATION_EXIT.isStandaloneEntrySignal()).isFalse();
    }

    @Test
    void feeRecordIsStillEntryEvidenceButNotStandalone() {
        // 锁定「两种语义并存」：FEE_RECORD 仍是入口证据（供 trailtype 判定的口径），
        // 但不是独立起点。两者不能混为一谈。
        assertThat(StateType.FEE_RECORD.isEntryEvidence()).isTrue();
        assertThat(StateType.FEE_RECORD.isStandaloneEntrySignal()).isFalse();
        assertThat(StateType.FEE_RECORD.isCapturePoint()).isTrue();
    }
}

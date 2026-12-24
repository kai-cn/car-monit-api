/*
 * @description 轨迹展示契约回归：模拟器生成的事件 locationCode 必须能被 car-monit-api 的
 *              changeData 字典解析（gantryip:/gantry:/gantryid:/bwlocation:/stationip:/station:/serviceip:），
 *              不能再使用旧版 toll:/tollip:/service: 这类 API 不认识的私有前缀。
 * @author WorkBuddy AI
 * @date 2026-12-24
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.EnumSet;
import java.util.HashSet;
import java.util.List;
import java.util.Random;
import java.util.Set;

import static org.assertj.core.api.Assertions.assertThat;

class TrajectoryDisplayContractTest {

    private static final Set<String> ALLOWED_PREFIXES = new HashSet<String>(java.util.Arrays.asList(
            "gantryip:", "gantry:", "gantryid:", "bwlocation:",
            "stationip:", "station:", "serviceip:", "service:"));

    @Test
    void everyEventUsesApiResolvableLocationCode() {
        RoadNetwork network = RoadNetworkFactory.build();
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        Random random = new Random(20261224L);
        long start = Instant.parse("2026-12-01T00:00:00Z").getEpochSecond();
        Set<StateType> needed = EnumSet.allOf(StateType.class);
        int events = 0;

        for (int i = 0; i < 300; i++) {
            TripPlan plan = planner.plan(random, Instant.ofEpochSecond(start + i * 900L));
            if (plan == null) {
                continue;
            }
            List<SimEvent> batch = factory.build(plan, random, Instant.ofEpochSecond(start + i * 900L), needed);
            for (SimEvent event : batch) {
                String code = event.getLocationCode();
                assertThat(code).as("%s 缺 locationCode", event.getStateType()).isNotBlank();
                assertThat(ALLOWED_PREFIXES.stream().anyMatch(code::startsWith))
                        .as("不可被 API 字典解析的 locationCode: %s (%s)", code, event.getStateType())
                        .isTrue();
                assertThat(code).doesNotContain("null");
                events++;
            }
        }
        assertThat(events).isGreaterThan(500);
    }
}

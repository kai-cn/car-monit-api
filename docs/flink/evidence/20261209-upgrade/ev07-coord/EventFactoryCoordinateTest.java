/*
 * @description EV-07 坐标兜底回归：造数事件必须随消息携带 lon/lat。
 *              e2e-real 实测 MISSING_COORDINATE 3608 条，根因是除 GantryCapture 外
 *              多数事件 payload 不带坐标、字典解析失败时无法绘制轨迹点。
 *              本测试锁死「所有事件类型都携带设施坐标」这一约束。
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

class EventFactoryCoordinateTest {

    @Test
    void everyGeneratedEventCarriesFacilityCoordinates() {
        RoadNetwork network = RoadNetworkFactory.build();
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        Random random = new Random(20261210L);
        long start = Instant.parse("2026-12-05T00:00:00Z").getEpochSecond();

        // 只关心坐标，8 类事件全部启用
        Set<StateType> needed = EnumSet.allOf(StateType.class);
        Set<StateType> seenTypes = new HashSet<StateType>();
        int events = 0;

        for (int i = 0; i < 400; i++) {
            TripPlan plan = planner.plan(random, Instant.ofEpochSecond(start + i * 600L));
            if (plan == null) {
                continue;
            }
            List<SimEvent> batch = factory.build(plan, random, Instant.ofEpochSecond(start + i * 600L), needed);
            for (SimEvent event : batch) {
                seenTypes.add(event.getStateType());
                Object lon = event.getPayload().get("lon");
                Object lat = event.getPayload().get("lat");
                assertThat(lon).as("%s 缺 lon", event.getStateType()).isNotNull();
                assertThat(lat).as("%s 缺 lat", event.getStateType()).isNotNull();
                double lo = ((Number) lon).doubleValue();
                double la = ((Number) lat).doubleValue();
                // 江西境内经纬度范围（粗判，防止把里程/ID 误写成坐标）
                assertThat(lo).as("%s lon 越界", event.getStateType()).isBetween(113.0D, 119.0D);
                assertThat(la).as("%s lat 越界", event.getStateType()).isBetween(24.0D, 31.0D);
                events++;
            }
        }

        assertThat(events).isGreaterThan(1000);
        // 覆盖至少 6 类事件，确保 7 个补坐标的方法都被测到
        assertThat(seenTypes.size()).as("覆盖事件类型数: %s", seenTypes).isGreaterThanOrEqualTo(6);
    }
}

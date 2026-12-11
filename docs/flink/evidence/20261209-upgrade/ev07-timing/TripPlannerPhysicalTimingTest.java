/*
 * @description EV-07 跨设施时序物理可达回归。
 *              根因：TripPlanner 用「里程桩号差 / 速度」推进相邻点时间，
 *              而 TrailVerifier 用「经纬度直线距离 / 时间差」校验速度。
 *              收费站/服务区经纬度偏离高速主线时，直线跨度远大于里程差，
 *              导致跨设施点对折算速度超标（如 StationCapture→GantryCapture）。
 *              本测试模拟校验器：按时间排序后，逐对用 GeoUtils 算隐含速度，
 *              锁死「同一行程任意相邻点 ≤ 200 km/h」这一质量约束。
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.geo.GeoUtils;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Random;

import static org.assertj.core.api.Assertions.assertThat;

class TripPlannerPhysicalTimingTest {

    private static final double MAX_KMH = 200D;

    @Test
    void everyTripIsPhysicallyReachableAcrossFacilities() {
        TripPlanner planner = new TripPlanner(RoadNetworkFactory.build());
        Random random = new Random(20261210L);
        long start = Instant.parse("2026-12-05T00:00:00Z").getEpochSecond();

        int trips = 0;
        int checkedPairs = 0;
        List<String> violations = new ArrayList<String>();

        for (int i = 0; i < 600; i++) {
            TripPlan plan = planner.plan(random, Instant.ofEpochSecond(start + i * 600L));
            if (plan == null || plan.getPoints().size() < 2) {
                continue;
            }
            trips++;

            // 模拟聚合层：轨迹点按 captureTime 排序（plan 内部已保证单调，这里再排一次贴近校验器）
            List<TripPoint> points = new ArrayList<TripPoint>(plan.getPoints());
            points.sort(Comparator.comparing(TripPoint::getTime));

            for (int j = 1; j < points.size(); j++) {
                TripPoint prev = points.get(j - 1);
                TripPoint curr = points.get(j);
                double[] a = coord(prev);
                double[] b = coord(curr);
                if (a == null || b == null) {
                    continue;
                }
                long seconds = curr.getTime().getEpochSecond() - prev.getTime().getEpochSecond();
                if (seconds <= 0) {
                    continue;
                }
                double speed = GeoUtils.distanceMeters(a[0], a[1], b[0], b[1]) / seconds * 3.6D;
                checkedPairs++;
                if (speed > MAX_KMH) {
                    violations.add(String.format("%s -> %s: %.0f km/h, %d s",
                            prev.getKind(), curr.getKind(), speed, seconds));
                }
            }
        }

        assertThat(trips).as("生成的行程数").isGreaterThan(100);
        assertThat(checkedPairs).as("检查的相邻点对数").isGreaterThan(1000);
        assertThat(violations).as("物理不可达点对（前 5 条）: %s",
                violations.subList(0, Math.min(5, violations.size()))).isEmpty();
    }

    private static double[] coord(TripPoint p) {
        if (p.getGantry() != null) {
            return new double[]{p.getGantry().getLon(), p.getGantry().getLat()};
        }
        if (p.getToll() != null) {
            return new double[]{p.getToll().getLon(), p.getToll().getLat()};
        }
        if (p.getService() != null) {
            return new double[]{p.getService().getLon(), p.getService().getLat()};
        }
        return null;
    }
}

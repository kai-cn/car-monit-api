/*
 * @description 行程生成的自洽性回归：同一趟行程内，相邻抓拍点隐含的速度必须物理可达。
 *              这个断言曾经长期缺席，于是「轨迹能画出来」被当成「轨迹合理」——
 *              实测出现 9.1 km / 51 s（640 km/h）的相邻门架点，地图上表现为瞬移。
 * @author deepseek-v4.1-flash
 * @date 2026-12-06
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.util.List;
import java.util.Random;

import static org.assertj.core.api.Assertions.assertThat;

class TripPlannerTest {

    /** 与 TrailVerifier 的阈值一致：超过 200 km/h 视为数据不可信。 */
    private static final double MAX_PLAUSIBLE_SPEED = 200D;

    @Test
    @DisplayName("单趟行程内相邻点隐含速度不超过 200km/h")
    void plannedTripHasPlausibleSpeed() {
        RoadNetwork network = RoadNetworkFactory.build();
        TripPlanner planner = new TripPlanner(network);
        Random random = new Random(20261206L);

        int trips = 0;
        double worst = 0D;
        String worstTrip = null;
        long start = java.time.Instant.parse("2026-12-05T00:00:00Z").getEpochSecond();

        for (int i = 0; i < 400; i++) {
            TripPlan plan = planner.plan(random, java.time.Instant.ofEpochSecond(start + i * 600L));
            if (plan == null) {
                continue;
            }
            trips++;
            List<TripPoint> points = plan.getPoints();
            for (int k = 1; k < points.size(); k++) {
                TripPoint a = points.get(k - 1);
                TripPoint b = points.get(k);
                double[] pa = coordinate(a);
                double[] pb = coordinate(b);
                if (pa == null || pb == null) {
                    continue;
                }
                long seconds = b.getTime().getEpochSecond() - a.getTime().getEpochSecond();
                if (seconds <= 0) {
                    continue;
                }
                double meters = haversine(pa[0], pa[1], pb[0], pb[1]);
                double speed = meters / seconds * 3.6D;
                if (speed > worst) {
                    worst = speed;
                    worstTrip = a.getKind() + "->" + b.getKind()
                            + " " + Math.round(meters) + "m/" + seconds + "s";
                }
            }
        }

        assertThat(trips).isGreaterThan(100);
        assertThat(worst)
                .as("最差相邻点速度 %s km/h，样例 %s", Math.round(worst), worstTrip)
                .isLessThanOrEqualTo(MAX_PLAUSIBLE_SPEED);
    }

    /** TripPoint 不带坐标，坐标挂在设施上（门架/收费站/服务区）。 */
    private static double[] coordinate(TripPoint point) {
        if (point.getGantry() != null) {
            return new double[]{point.getGantry().getLon(), point.getGantry().getLat()};
        }
        if (point.getToll() != null) {
            return new double[]{point.getToll().getLon(), point.getToll().getLat()};
        }
        if (point.getService() != null) {
            return new double[]{point.getService().getLon(), point.getService().getLat()};
        }
        return null;
    }

    private static double haversine(double lon1, double lat1, double lon2, double lat2) {
        double r1 = Math.toRadians(lat1);
        double r2 = Math.toRadians(lat2);
        double dLat = Math.toRadians(lat2 - lat1);
        double dLon = Math.toRadians(lon2 - lon1);
        double h = Math.sin(dLat / 2) * Math.sin(dLat / 2)
                + Math.cos(r1) * Math.cos(r2) * Math.sin(dLon / 2) * Math.sin(dLon / 2);
        return 2 * 6371000D * Math.asin(Math.sqrt(h));
    }
}

/*
 * @description EV-07 回归：跨设施流水事件的时间差必须与空间距离物理自洽。
 *              旧的 TripPlannerTest 只检查 TripPoint 时间轴，事件层还会叠加
 *              +0~3s 的随机偏移，且不同事件类型可能落在不同设施上；本测试按
 *              SimEvent.captureTime 排序后逐对计算速度，覆盖 FeeRecord→Exit、
 *              StationCapture→Gantry、ServiceArea→Gantry 三类跨设施跳变。
 * @author deepseek-v4.1-flash
 * @date 2026-12-09
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;

import static org.assertj.core.api.Assertions.assertThat;

class EventFactorySpeedTest {

    private static final double MAX_PLAUSIBLE_SPEED = 200D;

    @Test
    @DisplayName("事件流跨设施相邻事件速度不超过 200km/h（EV-07）")
    void eventStreamHasPlausibleSpeed() {
        RoadNetwork network = RoadNetworkFactory.build();
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        Random random = new Random(20261209L);
        Map<String, double[]> locations = locations(network);

        List<VehicleProfile> pool = new ArrayList<VehicleProfile>();
        for (int i = 0; i < 32; i++) {
            pool.add(VehicleProfile.random(new Random(9000L + i)));
        }

        int trips = 0;
        int events = 0;
        int skipped = 0;
        double worst = 0D;
        String worstPair = null;
        long start = Instant.parse("2026-09-01T00:00:00Z").getEpochSecond();

        for (int i = 0; i < 20_000; i++) {
            VehicleProfile vehicle = pool.get(random.nextInt(pool.size()));
            Instant entry = Instant.ofEpochSecond(start + (long) (random.nextDouble() * 90 * 86400L));
            TripPlan plan = planner.plan(random, entry, vehicle);
            if (plan == null) {
                continue;
            }
            trips++;
            List<SimEvent> list = factory.build(plan, random, Instant.now());
            list.sort(Comparator.comparing(SimEvent::getCaptureTime));
            events += list.size();

            for (int k = 1; k < list.size(); k++) {
                SimEvent a = list.get(k - 1);
                SimEvent b = list.get(k);
                double[] pa = locations.get(a.getLocationCode());
                double[] pb = locations.get(b.getLocationCode());
                if (pa == null || pb == null) {
                    skipped++;
                    continue;
                }
                long seconds = b.getCaptureTime().getEpochSecond() - a.getCaptureTime().getEpochSecond();
                if (seconds <= 0) {
                    continue;
                }
                double meters = haversine(pa[0], pa[1], pb[0], pb[1]);
                double speed = meters / seconds * 3.6D;
                if (speed > worst) {
                    worst = speed;
                    worstPair = a.getStateType() + "@" + a.getLocationCode()
                            + " -> " + b.getStateType() + "@" + b.getLocationCode()
                            + " " + Math.round(meters) + "m/" + seconds + "s";
                }
            }
        }

        assertThat(trips).isGreaterThan(15_000);
        assertThat(events).isGreaterThan(300_000);
        assertThat(skipped).as("无法解析位置的事件对数（不应大量出现）").isLessThan(events / 100);
        assertThat(worst)
                .as("最差事件速度 %s km/h，样例 %s", Math.round(worst), worstPair)
                .isLessThanOrEqualTo(MAX_PLAUSIBLE_SPEED);
    }

    private static Map<String, double[]> locations(RoadNetwork network) {
        Map<String, double[]> map = new HashMap<String, double[]>();
        for (RoadNetwork.Gantry g : network.getGantries()) {
            map.put("gantry:" + g.getCode(), new double[]{g.getLon(), g.getLat()});
            map.put("gantryid:" + g.getCode(), new double[]{g.getLon(), g.getLat()});
            map.put("bwlocation:" + g.getCode(), new double[]{g.getLon(), g.getLat()});
            if (g.getIp() != null) {
                map.put("gantryip:" + g.getIp(), new double[]{g.getLon(), g.getLat()});
            }
        }
        for (RoadNetwork.TollStation t : network.getTolls()) {
            map.put("station:" + t.getCode(), new double[]{t.getLon(), t.getLat()});
            if (t.getIp() != null) {
                map.put("stationip:" + t.getIp(), new double[]{t.getLon(), t.getLat()});
            }
        }
        for (RoadNetwork.ServiceArea s : network.getServices()) {
            map.put("service:" + s.getCode(), new double[]{s.getLon(), s.getLat()});
            if (s.getIp() != null) {
                map.put("serviceip:" + s.getIp(), new double[]{s.getLon(), s.getLat()});
            }
        }
        return map;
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

/*
 * @description EV-07 事件层物理可达回归（贴近 e2e-real 校验器）。
 *              在 TripPlannerPhysicalTimingTest 的「点层」基础上，进一步覆盖
 *              EventFactory -> EnvelopeParser 的转换层：
 *                - 用当前 EventFactory 生成全部 8 类事件；
 *                - 按 EnvelopeParser.resolveTime 的规则，从 payload 提取各类事件的 captureTime；
 *                - 用设备 payload 的 lon/lat（本轮坐标兜底后 8 类事件都携带）；
 *                - 同一行程（plan）内按 captureTime 排序，逐对用 GeoUtils 算隐含速度。
 *              e2e-real 的 1744 条超速来自 2026-12-06 旧造数器（随机撒点），
 *              造数器已于 2026-12-07 重写为按里程推进；本测试锁死当前代码链路物理可达，
 *              防止时序回归。
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.geo.GeoUtils;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.EnumSet;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.Set;

import static org.assertj.core.api.Assertions.assertThat;

class EventLayerPhysicalTimingTest {

    private static final double MAX_KMH = 200D;
    private static final DateTimeFormatter DB_TIME =
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");

    /** 与 EnvelopeParser.resolveTime 一致的字段映射。 */
    private static String[] timeFields(StateType type) {
        switch (type) {
            case GANTRY_CAPTURE:
            case STATION_CAPTURE:
                return new String[]{"snapshottime"};
            case PROV_CAPTURE:
                return new String[]{"headcapturetime"};
            case BORDER_WEIGHING:
                return new String[]{"checktime"};
            case FEE_RECORD:
                return new String[]{"transtime"};
            case FEE_STATION_ENTER:
                return new String[]{"entime"};
            case FEE_STATION_EXIT:
                return new String[]{"extime"};
            case SERVICE_AREA_CAPTURE:
                return new String[]{"crosstime"};
            default:
                return new String[]{"snapshottime"};
        }
    }

    @Test
    void everyTripEventsArePhysicallyReachable() {
        TripPlanner planner = new TripPlanner(RoadNetworkFactory.build());
        EventFactory factory = new EventFactory();
        long start = Instant.parse("2026-12-05T00:00:00Z").getEpochSecond();
        Set<StateType> needed = EnumSet.allOf(StateType.class);

        int trips = 0;
        int checkedPairs = 0;
        List<String> violations = new ArrayList<String>();

        // 多 seed × 每 seed 行程，规模对齐 e2e-real 的 5628 车，避免单一 seed 偶然通过
        long[] seeds = {20261210L, 20261207L, 20261206L, 20261205L, 20261204L, 20261203L};
        for (long seed : seeds) {
            Random random = new Random(seed);
            for (int i = 0; i < 1000; i++) {
            Instant t = Instant.ofEpochSecond(start + i * 600L);
            TripPlan plan = planner.plan(random, t);
            if (plan == null) {
                continue;
            }
            trips++;

            List<SimEvent> events = factory.build(plan, random, t, needed);
            List<Ev> pts = new ArrayList<Ev>();
            for (SimEvent e : events) {
                Map<String, Object> p = e.getPayload();
                Instant ct = extractTime(p, e.getStateType());
                Object lon = p.get("lon");
                Object lat = p.get("lat");
                if (ct == null || lon == null || lat == null) {
                    continue;
                }
                pts.add(new Ev(ct, ((Number) lon).doubleValue(), ((Number) lat).doubleValue(), e.getStateType()));
            }
            pts.sort(Comparator.comparing(x -> x.time));

            for (int j = 1; j < pts.size(); j++) {
                Ev prev = pts.get(j - 1);
                Ev curr = pts.get(j);
                long seconds = curr.time.getEpochSecond() - prev.time.getEpochSecond();
                if (seconds <= 0) {
                    continue;
                }
                double speed = GeoUtils.distanceMeters(prev.lon, prev.lat, curr.lon, curr.lat) / seconds * 3.6D;
                checkedPairs++;
                if (speed > MAX_KMH) {
                    violations.add(String.format("%s -> %s: %.0f km/h, %d s",
                            prev.type, curr.type, speed, seconds));
                }
            }
            }
        }

        assertThat(trips).as("生成的行程数").isGreaterThan(4500);
        assertThat(checkedPairs).as("检查的相邻事件点对数").isGreaterThan(50000);
        assertThat(violations).as("物理不可达事件点对（前 5 条）: %s",
                violations.subList(0, Math.min(5, violations.size()))).isEmpty();
    }

    private static Instant extractTime(Map<String, Object> payload, StateType type) {
        for (String f : timeFields(type)) {
            Object v = payload.get(f);
            if (v != null) {
                try {
                    return LocalDateTime.parse(String.valueOf(v), DB_TIME).toInstant(ZoneOffset.UTC);
                } catch (Exception ignored) {
                    return null;
                }
            }
        }
        return null;
    }

    private static final class Ev {
        final Instant time;
        final double lon;
        final double lat;
        final StateType type;

        Ev(Instant time, double lon, double lat, StateType type) {
            this.time = time;
            this.lon = lon;
            this.lat = lat;
            this.type = type;
        }
    }
}

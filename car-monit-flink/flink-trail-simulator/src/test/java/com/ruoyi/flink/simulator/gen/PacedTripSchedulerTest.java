package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.TreeMap;

import static org.assertj.core.api.Assertions.assertThat;

class PacedTripSchedulerTest {

    private static final class Recorded {
        final long realMs;
        final SimEvent event;

        Recorded(long realMs, SimEvent event) {
            this.realMs = realMs;
            this.event = event;
        }
    }

    @Test
    @DisplayName("produce 节拍：事件按行程业务时间间隔释放，单位时间速率平稳、无未来 ingest 倒置")
    void emitsEventsAtTravelTimePacingWithoutBursts() {
        RoadNetwork network = RoadNetworkFactory.build(20261202L);
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        Random random = new Random(20261224L);
        VehicleProfile[] pool = new VehicleProfile[3000];
        for (int i = 0; i < pool.length; i++) {
            pool[i] = VehicleProfile.random(new Random(70000L + i));
        }

        long realStart = 1_800_000_000_000L;
        Instant simStart = Instant.ofEpochMilli(realStart);
        double timeScale = 600D;
        PacedTripScheduler scheduler = new PacedTripScheduler(
                planner, factory, random, 4D, timeScale, 0D, 0D, 90L,
                20000, pool, simStart.toEpochMilli(), realStart);

        List<Recorded> emitted = new ArrayList<Recorded>();
        for (long t = realStart; t <= realStart + 45_000L; t += 50L) {
            final long tickTime = t;
            scheduler.advanceTo(t, true, (event, duplicate) -> {
                assertThat(duplicate).isFalse();
                emitted.add(new Recorded(tickTime, event));
            });
        }

        assertThat(scheduler.getTripsCreated()).isGreaterThan(80);
        assertThat(emitted.size()).isGreaterThan(2000);

        // 稳态窗口：最后 20 秒，按秒桶统计投递数
        Map<Long, Integer> perSecond = new TreeMap<Long, Integer>();
        int steadyTotal = 0;
        for (Recorded r : emitted) {
            if (r.realMs >= realStart + 25_000L && r.realMs < realStart + 45_000L) {
                long sec = (r.realMs - realStart) / 1000L;
                perSecond.merge(sec, 1, Integer::sum);
                steadyTotal++;
            }
        }
        assertThat(perSecond.size()).isEqualTo(20);
        double mean = (double) steadyTotal / 20D;
        double variance = 0D;
        int maxBucket = 0;
        for (int v : perSecond.values()) {
            variance += (v - mean) * (v - mean);
            maxBucket = Math.max(maxBucket, v);
        }
        double cv = Math.sqrt(variance / 20D) / mean;
        assertThat(cv).as("稳态每秒事件数变异系数（mean=%.1f, max=%d）", mean, maxBucket).isLessThan(0.45D);
        assertThat((double) maxBucket).as("稳态单秒峰值不应成倍突刺（mean=%.1f）", mean).isLessThan(mean * 1.8D);

        // 时间比：同一车牌相邻发车间隔的墙钟间隔 / (业务时间间隔 / timeScale) 接近 1
        Map<String, List<Recorded>> byPlate = new HashMap<String, List<Recorded>>();
        for (Recorded r : emitted) {
            byPlate.computeIfAbsent(r.event.getPlateKey(), k -> new ArrayList<Recorded>()).add(r);
        }
        List<Double> ratios = new ArrayList<Double>();
        for (List<Recorded> list : byPlate.values()) {
            for (int i = 1; i < list.size(); i++) {
                Recorded a = list.get(i - 1);
                Recorded b = list.get(i);
                double wallGapSec = (b.realMs - a.realMs) / 1000D;
                double simGapSec = (b.event.getCaptureTime().toEpochMilli()
                        - a.event.getCaptureTime().toEpochMilli()) / 1000D;
                if (simGapSec / timeScale > 0.3D) {
                    ratios.add(wallGapSec / (simGapSec / timeScale));
                }
            }
        }
        assertThat(ratios.size()).isGreaterThan(100);
        Collections.sort(ratios);
        double medianRatio = ratios.get(ratios.size() / 2);
        assertThat(medianRatio).as("墙钟间隔与模拟时间间隔比例中位数（timeScale=%.0f）", timeScale)
                .isBetween(0.8D, 1.2D);

        for (Recorded r : emitted) {
            assertThat(r.event.getIngestTime()).isAfterOrEqualTo(r.event.getCaptureTime());
        }
    }

    @Test
    @DisplayName("produce 节拍：重复与迟到注入开启后排空完成、无丢失")
    void lateAndDuplicateInjectionDrainCleanly() {
        RoadNetwork network = RoadNetworkFactory.build(20261203L);
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        Random random = new Random(42L);
        VehicleProfile[] pool = new VehicleProfile[500];
        for (int i = 0; i < pool.length; i++) {
            pool[i] = VehicleProfile.random(new Random(80000L + i));
        }

        long realStart = 1_800_000_000_000L;
        PacedTripScheduler scheduler = new PacedTripScheduler(
                planner, factory, random, 3D, 240D, 0.2D, 0.3D, 5L,
                20000, pool, realStart, realStart);

        final long[] totalDelivered = {0L};
        long realNow = realStart;
        for (; realNow <= realStart + 20_000L; realNow += 50L) {
            scheduler.advanceTo(realNow, true, (event, duplicate) -> {
                totalDelivered[0]++;
                assertThat(event.getIngestTime()).isAfterOrEqualTo(event.getCaptureTime());
            });
        }
        long beforeDrain = scheduler.getEventsDispatched();
        for (int i = 0; i < 4800 && (scheduler.activeTripCount() > 0
                || scheduler.pendingDelayedCount() > 0); i++) {
            realNow += 50L;
            scheduler.advanceTo(realNow, false, (event, duplicate) -> {
                totalDelivered[0]++;
                assertThat(event.getIngestTime()).isAfterOrEqualTo(event.getCaptureTime());
            });
        }
        assertThat(scheduler.getLateQueued()).isGreaterThan(20);
        assertThat(scheduler.getDuplicatesRequested()).isGreaterThan(10);
        assertThat(scheduler.pendingDelayedCount()).isZero();
        assertThat(beforeDrain).isGreaterThan(400L);
        assertThat(totalDelivered[0]).isEqualTo(scheduler.getEventsDispatched());
    }
}

/*
 * @description produce 模式的实时节拍调度器：按真实时钟（或 timeScale 倍速模拟时钟）推进，
 *              新行程按 tripsPerSecond 到达，同一行程的门架/收费/服务区流水在各自的业务时刻
 *              逐点发出，而不是整趟行程瞬间回放。保留重复投递与迟到投递注入能力。
 * @author WorkBuddy AI
 * @date 2026-12-24
 */
package com.ruoyi.flink.simulator.gen;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.PriorityQueue;
import java.util.Random;

/**
 * 按业务时间节拍逐点发车的调度器。
 *
 * <p>模拟时钟：{@code simNow(realMs) = simStart + (realMs - realStart) * timeScale}。
 * 行程在真实时刻 {@code r} 创建时，其入口业务时间约为 {@code simNow(r)}，第 k 个行程点的
 * 计划释放真实时刻为 {@code realStart + (point.time - simStart) / timeScale}，因此相邻门架之间的
 * 发送间隔严格等于行车时间间隔的 {@code 1/timeScale}：timeScale=1 即完全真实时间尺度。</p>
 */
public final class PacedTripScheduler {

    /** 事件投递回调。 */
    public interface EventSink {
        void emit(SimEvent event, boolean duplicate);
    }

    private static final class ActiveTrip {
        final TripPlan plan;
        int nextIndex;
        long dueRealMs;
        final long seq;

        ActiveTrip(TripPlan plan, long dueRealMs, long seq) {
            this.plan = plan;
            this.dueRealMs = dueRealMs;
            this.seq = seq;
        }
    }

    private static final class DelayedItem {
        final SimEvent event;
        final long dueRealMs;
        final boolean duplicate;

        DelayedItem(SimEvent event, long dueRealMs, boolean duplicate) {
            this.event = event;
            this.dueRealMs = dueRealMs;
            this.duplicate = duplicate;
        }
    }

    private final TripPlanner planner;
    private final EventFactory factory;
    private final Random random;
    private final double tripsPerSecond;
    private final double timeScale;
    private final double dupRate;
    private final double lateRate;
    private final long lateSeconds;
    private final int maxActiveTrips;
    private final VehicleProfile[] vehiclePool;
    private final long simStartEpochMs;
    private final long realStartMs;

    private long lastTickRealMs;
    private double tripCarry;
    private long sequence;
    private final PriorityQueue<ActiveTrip> activeTrips =
            new PriorityQueue<ActiveTrip>(256, new Comparator<ActiveTrip>() {
                @Override
                public int compare(ActiveTrip a, ActiveTrip b) {
                    int cmp = Long.compare(a.dueRealMs, b.dueRealMs);
                    return cmp != 0 ? cmp : Long.compare(a.seq, b.seq);
                }
            });
    private final List<DelayedItem> delayed = new ArrayList<DelayedItem>();
    private final Map<String, Instant> vehicleBusyUntil = new HashMap<String, Instant>();

    private long tripsCreated;
    private long eventsDispatched;
    private long duplicatesRequested;
    private long lateQueued;
    private long skippedBusy;
    private long skippedCapacity;

    public PacedTripScheduler(TripPlanner planner, EventFactory factory, Random random,
                              double tripsPerSecond, double timeScale,
                              double dupRate, double lateRate, long lateSeconds,
                              int maxActiveTrips, VehicleProfile[] vehiclePool,
                              long simStartEpochMs, long realStartMs) {
        this.planner = planner;
        this.factory = factory;
        this.random = random;
        this.tripsPerSecond = Math.max(0D, tripsPerSecond);
        this.timeScale = Math.max(0.01D, timeScale);
        this.dupRate = Math.max(0D, dupRate);
        this.lateRate = Math.max(0D, lateRate);
        this.lateSeconds = Math.max(0L, lateSeconds);
        this.maxActiveTrips = Math.max(1, maxActiveTrips);
        this.vehiclePool = vehiclePool;
        this.simStartEpochMs = simStartEpochMs;
        this.realStartMs = realStartMs;
        this.lastTickRealMs = realStartMs;
    }

    /** 当前模拟时钟。 */
    public Instant simNow(long realNowMs) {
        return Instant.ofEpochMilli(simStartEpochMs
                + (long) ((realNowMs - realStartMs) * timeScale));
    }

    /** 推进调度器到真实时刻 realNowMs，并投递所有到期事件。 */
    public void advanceTo(long realNowMs, EventSink sink) {
        advanceTo(realNowMs, true, sink);
    }

    /** 推进调度器；allowNewTrips=false 时只释放已有行程（用于收尾排空）。 */
    public void advanceTo(long realNowMs, boolean allowNewTrips, EventSink sink) {
        long deltaMs = Math.max(0L, realNowMs - lastTickRealMs);
        lastTickRealMs = realNowMs;

        if (allowNewTrips && tripsPerSecond > 0D) {
            tripCarry += deltaMs * tripsPerSecond / 1000D;
            int toCreate = (int) Math.min(tripCarry, 2000D);
            tripCarry -= toCreate;
            for (int i = 0; i < toCreate; i++) {
                createTrip(realNowMs);
            }
        }

        emitDue(realNowMs, sink);
    }

    private void createTrip(long realNowMs) {
        if (activeTrips.size() >= maxActiveTrips) {
            skippedCapacity++;
            return;
        }
        Instant nowSim = simNow(realNowMs);
        TripPlan plan = null;
        // 随机选车 + 冲突重试；同一车牌在时间轴上不允许重叠
        for (int attempt = 0; attempt < 10; attempt++) {
            VehicleProfile vehicle = vehiclePool != null && vehiclePool.length > 0
                    ? vehiclePool[random.nextInt(vehiclePool.length)] : null;
            // entryTime 回退 45s 抵消 planner 内 +0~49s 抖动，使入口事件在到达时刻附近发出
            Instant entryBase = nowSim.minusSeconds(45L + random.nextInt(10));
            TripPlan candidate = planner.plan(random, entryBase, vehicle);
            if (candidate == null) {
                continue;
            }
            Instant busy = vehicleBusyUntil.get(candidate.getVehicle().getPlateCore());
            if (busy != null && candidate.getEntryTime().isBefore(busy)) {
                continue;
            }
            plan = candidate;
            break;
        }
        if (plan == null) {
            skippedBusy++;
            return;
        }
        Instant lastPoint = plan.getEntryTime();
        for (TripPoint p : plan.getPoints()) {
            if (p.getTime() != null && p.getTime().isAfter(lastPoint)) {
                lastPoint = p.getTime();
            }
        }
        vehicleBusyUntil.put(plan.getVehicle().getPlateCore(), lastPoint);

        long due = dueRealMsOf(plan.getPoints().isEmpty() ? null : plan.getPoints().get(0).getTime(), realNowMs);
        activeTrips.add(new ActiveTrip(plan, due, sequence++));
        tripsCreated++;
    }

    private long dueRealMsOf(Instant pointTime, long fallbackNowMs) {
        if (pointTime == null) {
            return fallbackNowMs;
        }
        long offsetSimMs = pointTime.toEpochMilli() - simStartEpochMs;
        long offsetRealMs = (long) (offsetSimMs / timeScale);
        long due = realStartMs + offsetRealMs;
        return Math.max(realStartMs, due);
    }

    private void emitDue(long realNowMs, EventSink sink) {
        Instant simNowAtTick = simNow(realNowMs);
        while (!activeTrips.isEmpty() && activeTrips.peek().dueRealMs <= realNowMs) {
            ActiveTrip trip = activeTrips.poll();
            List<TripPoint> points = trip.plan.getPoints();
            if (trip.nextIndex >= points.size()) {
                continue;
            }
            TripPoint point = points.get(trip.nextIndex);
            List<SimEvent> events = factory.buildPoint(trip.plan, point, random, simNowAtTick);
            for (SimEvent event : events) {
                boolean dup = random.nextDouble() < dupRate;
                boolean late = lateRate > 0D && lateSeconds > 0L && random.nextDouble() < lateRate;
                if (late) {
                    long delayMs = (long) (lateSeconds * 1000D * (0.3D + random.nextDouble() * 0.7D));
                    delayed.add(new DelayedItem(event, realNowMs + delayMs, dup));
                    lateQueued++;
                } else {
                    dispatch(event, dup, simNowAtTick, realNowMs, sink);
                }
            }
            trip.nextIndex++;
            if (trip.nextIndex < points.size()) {
                Instant nextTime = points.get(trip.nextIndex).getTime();
                long nextDue = dueRealMsOf(nextTime, realNowMs);
                // 同一 tick 内（timeScale>1 时一个 tick 覆盖数十个模拟秒）多个行程会同时到期。
                // 若把 nextDue 截断到 realNowMs，会把晚到期的点提到队头，导致同一车牌的
                // 「上一趟出口」晚于「下一趟入口」进入 Kafka，Flink 切趟后出口变成迟到补点、
                // 拼进下一趟轨迹（同车瞬移 / 车速数千 km/h）。必须保留模拟时间对应的真实到期时刻，
                // 由优先队列按 dueRealMs 排序，保证同一车牌的事件按业务时间有序发出。
                trip.dueRealMs = Math.max(trip.dueRealMs, nextDue);
                activeTrips.offer(trip);
            }
        }

        if (!delayed.isEmpty()) {
            List<DelayedItem> remain = new ArrayList<DelayedItem>(delayed.size());
            for (DelayedItem d : delayed) {
                if (d.dueRealMs <= realNowMs) {
                    dispatch(d.event, d.duplicate, simNowAtTick, realNowMs, sink);
                } else {
                    remain.add(d);
                }
            }
            delayed.clear();
            delayed.addAll(remain);
        }
    }

    private void dispatch(SimEvent event, boolean duplicate, Instant simNowEmit,
                          long realNowMs, EventSink sink) {
        Instant ingest = simNowEmit.isBefore(event.getCaptureTime())
                ? event.getCaptureTime() : simNowEmit;
        event.setIngestTime(ingest);
        sink.emit(event, duplicate);
        eventsDispatched++;
        if (duplicate) {
            duplicatesRequested++;
        }
    }

    public int activeTripCount() {
        return activeTrips.size();
    }

    public int pendingDelayedCount() {
        return delayed.size();
    }

    public long getTripsCreated() {
        return tripsCreated;
    }

    public long getEventsDispatched() {
        return eventsDispatched;
    }

    public long getDuplicatesRequested() {
        return duplicatesRequested;
    }

    public long getLateQueued() {
        return lateQueued;
    }

    public long getSkippedBusy() {
        return skippedBusy;
    }

    public long getSkippedCapacity() {
        return skippedCapacity;
    }
}

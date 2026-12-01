package com.ruoyi.base.flink.aggregate;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.model.DictionarySnapshot;
import com.ruoyi.base.flink.model.LocationInfo;
import com.ruoyi.base.flink.model.PendingEvent;
import com.ruoyi.base.flink.model.TrafficEvent;
import com.ruoyi.base.flink.model.TrailVersion;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.api.common.state.BroadcastState;
import org.apache.flink.api.common.state.ListState;
import org.apache.flink.api.common.state.ListStateDescriptor;
import org.apache.flink.api.common.state.MapStateDescriptor;
import org.apache.flink.api.common.state.ReadOnlyBroadcastState;
import org.apache.flink.api.common.state.StateTtlConfig;
import org.apache.flink.api.common.state.ValueState;
import org.apache.flink.api.common.state.ValueStateDescriptor;
import org.apache.flink.api.common.time.Time;
import org.apache.flink.api.common.typeinfo.TypeInformation;
import org.apache.flink.api.common.typeinfo.Types;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.co.KeyedBroadcastProcessFunction;
import org.apache.flink.util.Collector;

import java.util.ArrayList;
import java.util.Iterator;
import java.util.List;

/**
 * 轨迹聚合主算子：
 * - 60 秒乱序容忍，超出后进入 pending 队列并定时重试；
 * - 12 小时空闲关单；
 * - 7 天切分、单轨迹 5000 点上限；
 * - 位置字典广播富集；
 * - 每个版本输出 Redis / GaussDB / 下游 Kafka。
 */
@Slf4j
public class TrailAggregateProcessFunction extends
        KeyedBroadcastProcessFunction<String, TrafficEvent, DictionarySnapshot, TrailVersion> {

    private static final long serialVersionUID = 1L;

    public static final String DICT_STATE_NAME = "trail-dict-state";
    public static final String DICT_VERSION_NAME = "trail-dict-version";
    public static final String TRAIL_STATE_NAME = "trail-state";
    public static final String PENDING_STATE_NAME = "trail-pending-events";
    public static final String PENDING_TIMER_NAME = "trail-pending-timer";
    public static final String IDLE_TIMER_NAME = "trail-idle-timer";

    /** 乱序事件最多重试 3 次后强制追加，避免 idle close 被长期推迟。 */
    private static final int MAX_ORDER_RETRY = 3;
    /** 缺失字典事件最多重试 20 次，等待广播状态补齐。 */
    private static final int MAX_DICT_RETRY = 20;

    private final TrailJobConfig config;
    private transient TrailAggregator aggregator;
    private transient ValueState<TrailState> trailState;
    private transient ListState<PendingEvent> pendingEvents;
    private transient ValueState<Long> pendingTimer;
    private transient ValueState<Long> idleTimer;

    public TrailAggregateProcessFunction(TrailJobConfig config) {
        this.config = config;
    }

    public static MapStateDescriptor<String, LocationInfo> dictStateDescriptor() {
        return new MapStateDescriptor<>(DICT_STATE_NAME,
                Types.STRING, TypeInformation.of(LocationInfo.class));
    }

    public static MapStateDescriptor<String, Long> dictVersionDescriptor() {
        return new MapStateDescriptor<>(DICT_VERSION_NAME, Types.STRING, Types.LONG);
    }

    @Override
    public void open(Configuration parameters) {
        aggregator = new TrailAggregator(config);
        ValueStateDescriptor<TrailState> trailDesc =
                new ValueStateDescriptor<>(TRAIL_STATE_NAME, TypeInformation.of(TrailState.class));
        trailDesc.enableTimeToLive(StateTtlConfig.newBuilder(Time.milliseconds(config.getStateTtlMs()))
                .setUpdateType(StateTtlConfig.UpdateType.OnCreateAndWrite)
                .setStateVisibility(StateTtlConfig.StateVisibility.NeverReturnExpired)
                .cleanupIncrementally(50, false)
                .build());
        trailState = getRuntimeContext().getState(trailDesc);
        pendingEvents = getRuntimeContext().getListState(
                new ListStateDescriptor<>(PENDING_STATE_NAME, TypeInformation.of(PendingEvent.class)));
        pendingTimer = getRuntimeContext().getState(
                new ValueStateDescriptor<>(PENDING_TIMER_NAME, Types.LONG));
        idleTimer = getRuntimeContext().getState(
                new ValueStateDescriptor<>(IDLE_TIMER_NAME, Types.LONG));
    }

    @Override
    public void processElement(TrafficEvent event, ReadOnlyContext ctx, Collector<TrailVersion> out)
            throws Exception {
        TrailState state = trailState.value();
        if (state == null) {
            state = new TrailState();
        }
        long now = System.currentTimeMillis();
        // 同一车牌已有待处理事件时，新事件保持排队，严格保证按到达顺序处理，
        // 避免字典尚未就绪时后续门架事件抢先创建轨迹。
        if (sizeOfPending() > 0) {
            addPending(event, now);
            schedulePending(ctx, now);
            return;
        }
        if (!state.isEmpty() && event.getCaptureTime() < state.getLastEventTime() - config.getMaxOutOfOrderMs()) {
            addPending(event, now);
            schedulePending(ctx, now);
            return;
        }
        ReadOnlyBroadcastState<String, LocationInfo> dictState =
                ctx.getBroadcastState(dictStateDescriptor());
        LocationInfo info = resolve(dictState, event.getLocationCode());
        if (info == null && event.getLocationCode() != null && !event.getLocationCode().isEmpty()) {
            // 字典广播可能晚于数据到达，先入 pending，等待字典补齐
            addPending(event, now);
            schedulePending(ctx, now);
            return;
        }
        ReadOnlyBroadcastState<String, Long> dictVersionState =
                ctx.getBroadcastState(dictVersionDescriptor());
        long dictVersion = currentDictVersion(dictVersionState);
        TrailVersion version = aggregator.append(state, event, info, dictVersion,
                ctx.timerService().currentWatermark());
        if (version != null) {
            out.collect(version);
        }
        scheduleIdle(ctx, state, now);
        trailState.update(state);
        if (!pendingTimerEmpty()) {
            schedulePending(ctx, now);
        }
    }

    @Override
    public void processBroadcastElement(DictionarySnapshot snapshot, Context ctx,
                                        Collector<TrailVersion> out) throws Exception {
        if (snapshot == null) {
            return;
        }
        BroadcastState<String, LocationInfo> dict = ctx.getBroadcastState(dictStateDescriptor());
        BroadcastState<String, Long> versionState = ctx.getBroadcastState(dictVersionDescriptor());
        long current = currentDictVersion(versionState);
        if (!snapshot.isFullSnapshot() && snapshot.getVersion() < current) {
            return;
        }
        if (snapshot.isFullSnapshot()) {
            dict.clear();
        }
        for (String key : snapshot.getDeletedKeys()) {
            dict.remove(key);
        }
        for (LocationInfo info : snapshot.getEntries().values()) {
            dict.put(info.getKey(), info);
        }
        versionState.put("v", snapshot.getVersion());
    }

    @Override
    public void onTimer(long timestamp, OnTimerContext ctx, Collector<TrailVersion> out) throws Exception {
        long now = System.currentTimeMillis();
        TrailState state = trailState.value();
        Long pendingDeadline = pendingTimer.value();
        if (pendingDeadline != null && timestamp >= pendingDeadline) {
            pendingTimer.clear();
            retryPending(ctx, state, out);
        }
        Long idleDeadline = idleTimer.value();
        if (idleDeadline != null && timestamp >= idleDeadline) {
            idleTimer.clear();
            state = trailState.value();
            if (state != null && !state.isEmpty()) {
                if (sizeOfPending() > 0) {
                    // 仍有乱序/缺字典事件待重试，延后关单，避免拆成两条轨迹
                    long next = now + config.getIdleCloseMs();
                    ctx.timerService().registerProcessingTimeTimer(next);
                    idleTimer.update(next);
                    return;
                }
                long deadline = state.getLastUpdateWall() + config.getIdleCloseMs();
                if (now >= deadline) {
                    TrailVersion version = aggregator.close(state, ctx.timerService().currentWatermark());
                    if (version != null) {
                        out.collect(version);
                    }
                    clearState();
                } else {
                    ctx.timerService().registerProcessingTimeTimer(deadline);
                    idleTimer.update(deadline);
                }
            }
        }
    }

    private void retryPending(OnTimerContext ctx, TrailState state,
                              Collector<TrailVersion> out) throws Exception {
        if (state == null) {
            state = new TrailState();
        }
        ReadOnlyBroadcastState<String, LocationInfo> dict = ctx.getBroadcastState(dictStateDescriptor());
        ReadOnlyBroadcastState<String, Long> versionState = ctx.getBroadcastState(dictVersionDescriptor());
        List<PendingEvent> all = new ArrayList<>();
        for (PendingEvent pending : pendingEvents.get()) {
            all.add(pending);
        }
        pendingEvents.clear();
        List<PendingEvent> retry = new ArrayList<>();
        boolean blocked = false;
        for (PendingEvent pending : all) {
            if (blocked) {
                retry.add(pending);
                continue;
            }
            TrafficEvent event = pending.getEvent();
            if (!state.isEmpty() && event.getCaptureTime() < state.getLastEventTime() - config.getMaxOutOfOrderMs()
                    && pending.getRetryCount() < MAX_ORDER_RETRY) {
                pending.setRetryCount(pending.getRetryCount() + 1);
                pending.setLastSeen(System.currentTimeMillis());
                retry.add(pending);
                blocked = true;
                continue;
            }
            LocationInfo info = resolve(dict, event.getLocationCode());
            if (info == null && event.getLocationCode() != null && !event.getLocationCode().isEmpty()) {
                if (pending.getRetryCount() < MAX_DICT_RETRY) {
                    pending.setRetryCount(pending.getRetryCount() + 1);
                    pending.setLastSeen(System.currentTimeMillis());
                    retry.add(pending);
                } else {
                    log.warn("[轨迹] 位置字典始终缺失，丢弃事件 plate={}, location={}",
                            event.getPlateKey(), event.getLocationCode());
                }
                blocked = true;
                continue;
            }
            TrailVersion version = aggregator.append(state, event, info,
                    currentDictVersion(versionState), ctx.timerService().currentWatermark());
            if (version != null) {
                out.collect(version);
            }
        }
        if (!retry.isEmpty()) {
            for (PendingEvent pending : retry) {
                pendingEvents.add(pending);
            }
            long now = System.currentTimeMillis();
            long deadline = now + config.getPendingRetryMs();
            ctx.timerService().registerProcessingTimeTimer(deadline);
            pendingTimer.update(deadline);
        }
        trailState.update(state);
    }

    private void addPending(TrafficEvent event, long now) throws Exception {
        if (sizeOfPending() >= config.getMaxPending()) {
            log.warn("[轨迹] pending 队列已满，丢弃事件 plate={}, uuid={}",
                    event.getPlateKey(), event.getPointUuid());
            return;
        }
        PendingEvent pending = new PendingEvent();
        pending.setEvent(event);
        pending.setRetryCount(0);
        pending.setFirstSeen(now);
        pending.setLastSeen(now);
        pendingEvents.add(pending);
    }

    private void schedulePending(ReadOnlyContext ctx, long now) throws Exception {
        Long current = pendingTimer.value();
        long deadline = now + config.getPendingRetryMs();
        if (current == null || current > deadline) {
            ctx.timerService().registerProcessingTimeTimer(deadline);
            pendingTimer.update(deadline);
        }
    }

    private void scheduleIdle(ReadOnlyContext ctx, TrailState state, long now) throws Exception {
        long deadline = now + config.getIdleCloseMs();
        Long current = idleTimer.value();
        if (current == null || current > deadline) {
            ctx.timerService().registerProcessingTimeTimer(deadline);
            idleTimer.update(deadline);
        }
        state.setLastUpdateWall(now);
    }

    private int sizeOfPending() throws Exception {
        int size = 0;
        for (PendingEvent ignored : pendingEvents.get()) {
            size++;
        }
        return size;
    }

    private boolean pendingTimerEmpty() throws Exception {
        return pendingTimer.value() == null;
    }

    private void clearState() throws Exception {
        trailState.clear();
        pendingEvents.clear();
        pendingTimer.clear();
        idleTimer.clear();
    }

    private LocationInfo resolve(ReadOnlyBroadcastState<String, LocationInfo> dict, String code)
            throws Exception {
        if (code == null || code.isEmpty()) {
            return null;
        }
        LocationInfo info = dict.get(code);
        if (info != null) {
            return info;
        }
        int idx = code.indexOf(':');
        String suffix = idx >= 0 ? code.substring(idx + 1) : code;
        String prefix = idx >= 0 ? code.substring(0, idx) : "";
        String[] candidates;
        if ("gantryip".equals(prefix)) {
            candidates = new String[]{"gantry:" + suffix};
        } else if ("gantry".equals(prefix)) {
            candidates = new String[]{"gantryip:" + suffix};
        } else if ("stationip".equals(prefix)) {
            candidates = new String[]{"station:" + suffix};
        } else if ("station".equals(prefix)) {
            candidates = new String[]{"stationip:" + suffix};
        } else {
            candidates = new String[]{"gantry:" + suffix, "gantryip:" + suffix,
                    "station:" + suffix, "stationip:" + suffix};
        }
        for (String candidate : candidates) {
            LocationInfo found = dict.get(candidate);
            if (found != null) {
                return found;
            }
        }
        return null;
    }

    private long currentDictVersion(ReadOnlyBroadcastState<String, Long> state) throws Exception {
        Long value = state.get("v");
        return value == null ? 0L : value;
    }
}

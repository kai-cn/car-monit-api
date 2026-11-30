package com.ruoyi.base.flink.aggregate;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.dictionary.DictionarySnapshot;
import com.ruoyi.base.flink.dictionary.LocationInfo;
import com.ruoyi.base.flink.model.ActiveTrail;
import com.ruoyi.base.flink.model.DlqRecord;
import com.ruoyi.base.flink.model.PendingEvent;
import com.ruoyi.base.flink.model.StandardTrafficEvent;
import com.ruoyi.base.flink.model.TrailVersion;
import com.ruoyi.base.flink.util.FlinkOutputTags;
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
import org.apache.flink.metrics.Counter;
import org.apache.flink.streaming.api.TimerService;
import org.apache.flink.streaming.api.functions.co.KeyedBroadcastProcessFunction;
import org.apache.flink.util.Collector;

import java.util.ArrayList;
import java.util.Iterator;
import java.util.List;

@Slf4j
public class TrailAggregateProcessFunction extends
        KeyedBroadcastProcessFunction<String, StandardTrafficEvent, DictionarySnapshot, TrailVersion> {

    private static final long serialVersionUID = 1L;
    public static final String DICT_STATE_NAME = "location-dict";
    public static final String DICT_VERSION_STATE_NAME = "location-dict-version";
    private static final String VERSION_KEY = "v";

    private final TrailJobConfig config;
    private final TrailAggregator aggregator;

    private transient ValueState<ActiveTrail> activeTrailState;
    private transient ListState<PendingEvent> pendingState;
    private transient ValueState<Long> retryTimerState;
    private transient ValueState<Long> idleTimerState;
    private transient ValueState<Long> lastActivityState;
    private transient MapStateDescriptor<String, LocationInfo> dictDescriptor;
    private transient MapStateDescriptor<String, Long> dictVersionDescriptor;

    private transient Counter versionCounter;
    private transient Counter pendingCounter;
    private transient Counter lateCounter;
    private transient Counter overflowCounter;
    private transient Counter unresolvedLocationCounter;

    public TrailAggregateProcessFunction(TrailJobConfig config) {
        this.config = config;
        this.aggregator = new TrailAggregator(
                config.trailGapMs(), config.getLateToleranceMs(), config.getMaxPointsPerTrail());
    }

    public static MapStateDescriptor<String, LocationInfo> dictionaryDescriptor() {
        return new MapStateDescriptor<>(DICT_STATE_NAME, Types.STRING,
                TypeInformation.of(LocationInfo.class));
    }

    public static MapStateDescriptor<String, Long> dictionaryVersionDescriptor() {
        return new MapStateDescriptor<>(DICT_VERSION_STATE_NAME, Types.STRING, Types.LONG);
    }

    @Override
    public void open(Configuration parameters) throws Exception {
        StateTtlConfig ttl = StateTtlConfig
                .newBuilder(Time.milliseconds(config.trailStateTtlMs()))
                .setUpdateType(StateTtlConfig.UpdateType.OnCreateAndWrite)
                .setStateVisibility(StateTtlConfig.StateVisibility.NeverReturnExpired)
                .cleanupInRocksdbCompactFilter(10_000L)
                .build();

        ValueStateDescriptor<ActiveTrail> trailDescriptor = new ValueStateDescriptor<>(
                "active-trail", TypeInformation.of(ActiveTrail.class));
        trailDescriptor.enableTimeToLive(ttl);
        activeTrailState = getRuntimeContext().getState(trailDescriptor);

        ListStateDescriptor<PendingEvent> pendingDescriptor = new ListStateDescriptor<>(
                "pending-events", TypeInformation.of(PendingEvent.class));
        pendingDescriptor.enableTimeToLive(ttl);
        pendingState = getRuntimeContext().getListState(pendingDescriptor);

        ValueStateDescriptor<Long> timerDescriptor = new ValueStateDescriptor<>(
                "retry-timer", TypeInformation.of(Long.class));
        timerDescriptor.enableTimeToLive(ttl);
        retryTimerState = getRuntimeContext().getState(timerDescriptor);

        ValueStateDescriptor<Long> idleDescriptor = new ValueStateDescriptor<>(
                "idle-close-timer", TypeInformation.of(Long.class));
        idleDescriptor.enableTimeToLive(ttl);
        idleTimerState = getRuntimeContext().getState(idleDescriptor);

        ValueStateDescriptor<Long> activityDescriptor = new ValueStateDescriptor<>(
                "last-activity-time", TypeInformation.of(Long.class));
        activityDescriptor.enableTimeToLive(ttl);
        lastActivityState = getRuntimeContext().getState(activityDescriptor);

        dictDescriptor = dictionaryDescriptor();
        dictVersionDescriptor = dictionaryVersionDescriptor();

        versionCounter = getRuntimeContext().getMetricGroup().counter("trail_version_total");
        pendingCounter = getRuntimeContext().getMetricGroup().counter("pending_event_total");
        lateCounter = getRuntimeContext().getMetricGroup().counter("late_event_total");
        overflowCounter = getRuntimeContext().getMetricGroup().counter("pending_overflow_total");
        unresolvedLocationCounter = getRuntimeContext().getMetricGroup().counter("location_unresolved_total");
    }

    @Override
    public void processElement(StandardTrafficEvent event, ReadOnlyContext ctx,
                               Collector<TrailVersion> out) throws Exception {
        if (event == null || isBlank(event.getPlateKey()) || event.getCaptureTime() <= 0) {
            ctx.output(FlinkOutputTags.INVALID_EVENT,
                    invalidRecord(event, "MISSING_REQUIRED_FIELD", "缺少车牌或业务时间"));
            return;
        }
        enrichLocation(event, ctx.getBroadcastState(dictDescriptor));

        long now = System.currentTimeMillis();
        TrailAggregator.MergeResult result = aggregator.process(activeTrailState.value(), event, now);
        if (result.getTrail() == null) {
            activeTrailState.clear();
            pendingState.clear();
            retryTimerState.clear();
            idleTimerState.clear();
            lastActivityState.clear();
        } else {
            activeTrailState.update(result.getTrail());
            lastActivityState.update(now);
            scheduleIdleClose(ctx.timerService(), now);
        }
        for (TrailVersion version : result.getVersions()) {
            versionCounter.inc();
            out.collect(version);
        }
        if (result.needsPending()) {
            int size = countPending();
            if (size >= config.getPendingMaxSize()) {
                overflowCounter.inc();
                ctx.output(FlinkOutputTags.PENDING_OVERFLOW,
                        overflowRecord(event, "待处理队列达到上限 " + config.getPendingMaxSize()));
            } else {
                pendingState.add(result.getPending());
                pendingCounter.inc();
                scheduleRetry(ctx.timerService(), now);
            }
        }
        if (result.isLate()) {
            lateCounter.inc();
            ctx.output(FlinkOutputTags.LATE_EVENT, lateRecord(event, result.getLateReason()));
        }
        if (result.isOverflow()) {
            overflowCounter.inc();
            ctx.output(FlinkOutputTags.PENDING_OVERFLOW, overflowRecord(event, result.getOverflowReason()));
        }
    }

    @Override
    public void processBroadcastElement(DictionarySnapshot snapshot, Context ctx,
                                        Collector<TrailVersion> out) throws Exception {
        if (snapshot == null) {
            return;
        }
        BroadcastState<String, Long> versionState = ctx.getBroadcastState(dictVersionDescriptor);
        Long current = versionState.get(VERSION_KEY);
        if (current != null && snapshot.getVersion() <= current) {
            log.info("[Flink字典] 拒绝旧版本快照 {} <= {}", snapshot.getVersion(), current);
            return;
        }
        if (snapshot.isFullSnapshot()
                && (snapshot.getEntries() == null || snapshot.getEntries().isEmpty())
                && (snapshot.getDeletedKeys() == null || snapshot.getDeletedKeys().isEmpty())) {
            log.warn("[Flink字典] 收到空全量快照，保留现有广播状态");
            return;
        }
        BroadcastState<String, LocationInfo> dict = ctx.getBroadcastState(dictDescriptor);
        if (snapshot.isFullSnapshot()) {
            dict.clear();
        }
        if (snapshot.getEntries() != null) {
            for (LocationInfo info : snapshot.getEntries().values()) {
                if (info != null && info.getKey() != null) {
                    dict.put(info.getKey(), info);
                }
            }
        }
        if (snapshot.getDeletedKeys() != null) {
            for (String key : snapshot.getDeletedKeys()) {
                dict.remove(key);
            }
        }
        versionState.put(VERSION_KEY, snapshot.getVersion());
        log.info("[Flink字典] 应用快照 version={}, entries={}, deleted={}",
                snapshot.getVersion(),
                snapshot.getEntries() == null ? 0 : snapshot.getEntries().size(),
                snapshot.getDeletedKeys() == null ? 0 : snapshot.getDeletedKeys().size());
    }

    @Override
    public void onTimer(long timestamp, OnTimerContext ctx, Collector<TrailVersion> out) throws Exception {
        Long retryAt = retryTimerState.value();
        if (retryAt != null && timestamp >= retryAt) {
            retryTimerState.clear();
            flushPending(timestamp, ctx, out);
        }
        Long idleAt = idleTimerState.value();
        if (idleAt != null && timestamp >= idleAt) {
            idleTimerState.clear();
            handleIdleClose(timestamp, ctx, out);
        }
    }

    private void flushPending(long timestamp, OnTimerContext ctx, Collector<TrailVersion> out)
            throws Exception {
        List<PendingEvent> pending = new ArrayList<>();
        Iterator<PendingEvent> iterator = pendingState.get().iterator();
        while (iterator.hasNext()) {
            pending.add(iterator.next());
        }
        pendingState.clear();
        if (pending.isEmpty()) {
            return;
        }
        TrailAggregator.FlushResult result = aggregator.flush(
                activeTrailState.value(), pending, timestamp, config.getPendingMaxRetry());
        if (result.getTrail() == null) {
            activeTrailState.clear();
            lastActivityState.clear();
        } else {
            activeTrailState.update(result.getTrail());
            lastActivityState.update(timestamp);
        }
        for (TrailVersion version : result.getVersions()) {
            versionCounter.inc();
            out.collect(version);
        }
        boolean needReschedule = false;
        for (PendingEvent remaining : result.getRemaining()) {
            pendingState.add(remaining);
            needReschedule = true;
        }
        for (StandardTrafficEvent late : result.getLate()) {
            lateCounter.inc();
            ctx.output(FlinkOutputTags.LATE_EVENT, lateRecord(late, "待处理队列重试失败"));
        }
        for (StandardTrafficEvent overflow : result.getOverflow()) {
            overflowCounter.inc();
            ctx.output(FlinkOutputTags.PENDING_OVERFLOW, overflowRecord(overflow, "轨迹点数超过上限"));
        }
        if (needReschedule) {
            scheduleRetry(ctx.timerService(), timestamp);
        }
    }

    private void handleIdleClose(long timestamp, OnTimerContext ctx, Collector<TrailVersion> out)
            throws Exception {
        Long lastActivity = lastActivityState.value();
        if (lastActivity == null) {
            lastActivity = timestamp;
        }
        long deadline = lastActivity + config.getIdleCloseMs();
        if (timestamp < deadline) {
            idleTimerState.update(deadline);
            ctx.timerService().registerProcessingTimeTimer(deadline);
            return;
        }
        if (countPending() > 0) {
            long next = timestamp + config.getPendingRetryMs();
            idleTimerState.update(next);
            ctx.timerService().registerProcessingTimeTimer(next);
            return;
        }
        ActiveTrail trail = activeTrailState.value();
        if (trail != null && !trail.getPoints().isEmpty()) {
            TrailVersion closed = aggregator.close(trail, timestamp, TrailVersion.REASON_IDLE_CLOSE);
            if (closed != null) {
                versionCounter.inc();
                out.collect(closed);
            }
        }
        activeTrailState.clear();
        pendingState.clear();
        retryTimerState.clear();
        idleTimerState.clear();
        lastActivityState.clear();
    }

    private void scheduleRetry(TimerService timerService, long now) throws Exception {
        Long scheduled = retryTimerState.value();
        if (scheduled == null) {
            long next = now + config.getPendingRetryMs();
            timerService.registerProcessingTimeTimer(next);
            retryTimerState.update(next);
        }
    }

    private void scheduleIdleClose(TimerService timerService, long now) throws Exception {
        if (idleTimerState.value() == null) {
            long next = now + config.getIdleCloseMs();
            timerService.registerProcessingTimeTimer(next);
            idleTimerState.update(next);
        }
    }

    private int countPending() throws Exception {
        int size = 0;
        for (PendingEvent ignored : pendingState.get()) {
            size++;
        }
        return size;
    }

    private void enrichLocation(StandardTrafficEvent event, ReadOnlyBroadcastState<String, LocationInfo> dict)
            throws Exception {
        String locationCode = event.getLocationCode();
        if (isBlank(locationCode)) {
            event.addQualityFlag("location_missing");
            unresolvedLocationCounter.inc();
            return;
        }
        LocationInfo info = dict.get(locationCode);
        if (info == null) {
            info = dict.get(bareCode(locationCode));
        }
        if (info == null && locationCode.startsWith("gantryip:")) {
            info = dict.get("gantry:" + bareCode(locationCode));
        }
        if (info == null && locationCode.startsWith("stationip:")) {
            info = dict.get("station:" + bareCode(locationCode));
        }
        if (info == null) {
            event.addQualityFlag("location_unresolved");
            unresolvedLocationCounter.inc();
            if (locationCode.startsWith("gantry:") || locationCode.startsWith("station:")) {
                event.setLocationId(bareCode(locationCode));
                event.setLocationResolved(true);
            }
            return;
        }
        if (isBlank(event.getLocationId())) {
            event.setLocationId(info.getStandardCode());
        }
        event.setLocationResolved(!isBlank(event.getLocationId()));
        if (!event.isLocationResolved()) {
            event.addQualityFlag("location_unresolved");
            unresolvedLocationCounter.inc();
        }
        if (isBlank(event.getRoadCode())) {
            event.setRoadCode(info.getRoadCode());
        }
        if (isBlank(event.getSectionCode())) {
            event.setSectionCode(info.getSectionCode());
        }
        if (isBlank(event.getOrgCode())) {
            event.setOrgCode(info.getOrgCode());
        }
        if (isBlank(event.getPileNo())) {
            event.setPileNo(info.getPileNo());
        }
        if (isBlank(event.getLon())) {
            event.setLon(info.getLon());
        }
        if (isBlank(event.getLat())) {
            event.setLat(info.getLat());
        }
    }

    private String bareCode(String code) {
        int idx = code.indexOf(':');
        return idx > 0 ? code.substring(idx + 1) : code;
    }

    private DlqRecord invalidRecord(StandardTrafficEvent event, String code, String reason) {
        DlqRecord record = new DlqRecord(DlqRecord.TYPE_INVALID, code, reason);
        if (event != null) {
            record.setEventId(event.getEventId());
            record.setPointUuid(event.getPointUuid());
            record.setStateType(event.getStateType());
            record.setPlateKey(event.getPlateKey());
            record.setRawMessage(event.getRawMessage());
        }
        return record;
    }

    private DlqRecord lateRecord(StandardTrafficEvent event, String reason) {
        DlqRecord record = new DlqRecord(DlqRecord.TYPE_LATE, "LATE_EVENT", reason);
        record.setEventId(event.getEventId());
        record.setPointUuid(event.getPointUuid());
        record.setStateType(event.getStateType());
        record.setPlateKey(event.getPlateKey());
        record.setRawMessage(event.getRawMessage());
        return record;
    }

    private DlqRecord overflowRecord(StandardTrafficEvent event, String reason) {
        DlqRecord record = new DlqRecord(DlqRecord.TYPE_OVERFLOW, "PENDING_OVERFLOW", reason);
        record.setEventId(event.getEventId());
        record.setPointUuid(event.getPointUuid());
        record.setStateType(event.getStateType());
        record.setPlateKey(event.getPlateKey());
        record.setRawMessage(event.getRawMessage());
        return record;
    }

    private boolean isBlank(String value) {
        return value == null || value.trim().isEmpty();
    }
}

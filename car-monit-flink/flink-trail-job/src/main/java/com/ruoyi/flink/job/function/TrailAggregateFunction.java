/*
 * @description 轨迹聚合核心算子。每车牌一个 keyed state，完成：
 *              去重 → 乱序插入 → 行程切分 → 出入口识别 → 完整性判定 → 节流发布。
 *
 *              与设计文档 v2 的关键差异（详见 docs/flink/01-架构评审与实现决策.md）：
 *              1) 不设独立 pending 队列：整条轨迹点集就是有序缓冲，乱序点直接二分插入，
 *                 避免「队列溢出丢点」与「重试窗口」两套状态；
 *              2) 去重放在本算子内（pointUuid MapState），不额外 keyBy(eventId)；
 *              3) 除 7 天断链外，增加「出口闭合」「48h 兜底」「点数上限」三种切分条件，
 *                 否则通勤车辆连续 6 天行程会被合并成一条无法分析的巨型轨迹；
 *              4) 发布采用幂等 upsert，因此不需要 watermark 才能保证顺序正确——
 *                 迟到点重排后重新发布即可，读侧始终看到最新完整轨迹。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.function;

import org.apache.flink.api.common.functions.OpenContext;
import com.ruoyi.flink.common.codec.TrailPointCodec;
import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.model.EnterExitInfo;
import com.ruoyi.flink.common.model.StandardEvent;
import com.ruoyi.flink.common.model.TrailFittingRow;
import com.ruoyi.flink.common.model.TrailMeta;
import com.ruoyi.flink.common.model.TrailPoint;
import com.ruoyi.flink.common.model.TrailSplitPolicy;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Hashing;
import com.ruoyi.flink.job.sink.DlqRecord;
import org.apache.flink.api.common.state.ListState;
import org.apache.flink.api.common.state.ListStateDescriptor;
import org.apache.flink.api.common.state.MapState;
import org.apache.flink.api.common.state.MapStateDescriptor;
import org.apache.flink.api.common.state.StateTtlConfig;
import org.apache.flink.api.common.state.ValueState;
import org.apache.flink.api.common.state.ValueStateDescriptor;
import org.apache.flink.metrics.Counter;
import org.apache.flink.streaming.api.functions.KeyedProcessFunction;
import org.apache.flink.util.Collector;
import org.apache.flink.util.OutputTag;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;

/**
 * 车牌维度的轨迹聚合。
 */
public class TrailAggregateFunction extends KeyedProcessFunction<String, StandardEvent, TrailFittingRow> {

    private static final long serialVersionUID = 1L;
    private static final Logger LOG = LoggerFactory.getLogger(TrailAggregateFunction.class);

    /** 超窗迟到事件侧输出。 */
    public static final OutputTag<DlqRecord> LATE_TAG =
            new OutputTag<DlqRecord>("late-events", org.apache.flink.api.common.typeinfo.TypeInformation.of(DlqRecord.class));

    private final PipelineOptions options;
    private final long splitGapMs;
    private final long maxDurationMs;
    private final long reopenWindowMs;
    private final long publishIntervalMs;
    private final long idlePublishMs;
    private final long idleCloseMs;
    private final int maxPoints;
    private final boolean closeOnExit;
    /** 闭合发布完成后清理本车牌全部状态（仅高速灌数压测开启；默认 false 保持补点重开语义）。 */
    private final boolean cleanupClosedEnabled;
    /** 闭合防抖毫秒数（>0 时闭合后不立即发版，等定时器到点连同尾点一次发完；默认 0 保持原行为）。 */
    private final long closeDebounceMs;
    private final String trailTypePolicy;
    private final String homeProvince;

    private transient ValueState<TrailMeta> metaState;
    private transient ListState<TrailPoint> pointsState;
    private transient MapState<String, Long> dedupState;

    private transient Counter duplicateCounter;
    private transient Counter createdCounter;
    private transient Counter closedCounter;
    private transient Counter publishedCounter;
    private transient Counter lateCounter;

    public TrailAggregateFunction(PipelineOptions options) {
        this.options = options;
        this.splitGapMs = options.splitGapMs();
        this.maxDurationMs = options.maxTripDurationMs();
        this.reopenWindowMs = options.reopenWindowMs();
        this.publishIntervalMs = options.publishIntervalMs();
        this.idlePublishMs = options.idlePublishMs();
        this.idleCloseMs = options.getLong("trail.split.idle-close.ms");
        this.maxPoints = options.maxPoints();
        this.closeOnExit = options.closeOnExit();
        this.cleanupClosedEnabled = Boolean.parseBoolean(options.get("trail.state.cleanup-closed.enabled", "false"));
        this.closeDebounceMs = Long.parseLong(options.get("trail.close.debounce.ms", "0"));
        this.trailTypePolicy = options.trailTypePolicy();
        this.homeProvince = options.homeProvince();
    }

    @Override
    public void open(OpenContext parameters) {

        StateTtlConfig ttl = StateTtlConfig.newBuilder(java.time.Duration.ofDays(options.getLong("job.state.ttl.days")))
                .setUpdateType(StateTtlConfig.UpdateType.OnCreateAndWrite)
                .setStateVisibility(StateTtlConfig.StateVisibility.NeverReturnExpired)
                .build();

        ValueStateDescriptor<TrailMeta> metaDescriptor =
                new ValueStateDescriptor<TrailMeta>("trail-meta", TrailMeta.class);
        metaDescriptor.enableTimeToLive(ttl);
        metaState = getRuntimeContext().getState(metaDescriptor);

        ListStateDescriptor<TrailPoint> pointsDescriptor =
                new ListStateDescriptor<TrailPoint>("trail-points", TrailPoint.class);
        pointsDescriptor.enableTimeToLive(ttl);
        pointsState = getRuntimeContext().getListState(pointsDescriptor);

        StateTtlConfig dedupTtl = StateTtlConfig.newBuilder(java.time.Duration.ofMillis(options.getLong("trail.dedup.ttl.ms")))
                .setUpdateType(StateTtlConfig.UpdateType.OnCreateAndWrite)
                .setStateVisibility(StateTtlConfig.StateVisibility.NeverReturnExpired)
                .build();
        MapStateDescriptor<String, Long> dedupDescriptor =
                new MapStateDescriptor<String, Long>("trail-dedup", String.class, Long.class);
        dedupDescriptor.enableTimeToLive(dedupTtl);
        dedupState = getRuntimeContext().getMapState(dedupDescriptor);

        duplicateCounter = getRuntimeContext().getMetricGroup().counter("trail.duplicates");
        createdCounter = getRuntimeContext().getMetricGroup().counter("trail.created");
        closedCounter = getRuntimeContext().getMetricGroup().counter("trail.closed");
        publishedCounter = getRuntimeContext().getMetricGroup().counter("trail.published");
        lateCounter = getRuntimeContext().getMetricGroup().counter("trail.late");
    }

    @Override
    public void processElement(StandardEvent event, Context ctx, Collector<TrailFittingRow> out) throws Exception {
        long now = ctx.timerService().currentProcessingTime();

        // 去重键取「车牌 + sourceKey」：sourceKey 即 pointUuid（收费三表=cid、抓拍五表=datauuid），
        // 确定性生成，重放同一事件集天然命中；补点是新 sourceKey，不受影响。
        String dedupKey = event.getPlateKey() + "|" + event.getPointUuid();
        Long seen = dedupState.get(dedupKey);
        if (seen != null) {
            duplicateCounter.inc();
            return;
        }
        dedupState.put(dedupKey, event.getCaptureTime().toEpochMilli());

        TrailMeta meta = metaState.value();
        if (meta == null) {
            meta = newTrail(event);
            createdCounter.inc();
        } else if (isTooOld(meta, event)) {
            lateCounter.inc();
            emitLate(ctx, event, "TOO_OLD", "事件时间早于当前轨迹起点超过切分窗口");
            return;
        } else if (isSecondEntry(meta, event)) {
            // 同一辆车在「上一趟还没闭合」时又出现了入场事件：真实数据里出口漏拍很常见，
            // 若不开新趟，两趟的点会按时间插进同一条 cid，地图上就是「同车瞬移」
            // （实测出现过 9.1 km / 51 s）。判定条件要求已经真正上路（点数 ≥ 2），
            // 这样同一趟的「入场站 + 站级抓拍」两条入场证据不会互相触发切分。
            publish(meta, out, now, true);
            closedCounter.inc();
            resetPoints();
            meta = newTrail(event);
            createdCounter.inc();
        } else if (shouldSplit(meta, event)) {
            publish(meta, out, now, true);
            closedCounter.inc();
            resetPoints();
            meta = newTrail(event);
            createdCounter.inc();
        } else if (meta.isClosed()) {
            // 出口后短时间内到达的补点：重开同一 cid，修订轨迹而不是新造一条
            meta.setClosed(false);
            meta.setClosedAt(null);
        }

        insertPoint(meta, event);
        applyEnterExit(meta, event);
        meta.setTrailType(meta.evaluateTrailType(trailTypePolicy, homeProvince));
        meta.setLastUpdateProcessingTime(now);

        if (closeOnExit && event.getStateType().isExitEvidence() && meta.getExit() != null) {
            meta.setClosed(true);
            meta.setClosedAt(event.getCaptureTime());
            closedCounter.inc();
        }

        if (meta.getNextTimerAt() <= now) {
            long timerAt = now + idlePublishMs;
            ctx.timerService().registerProcessingTimeTimer(timerAt);
            meta.setNextTimerAt(timerAt);
        }

        boolean dirty = meta.getPointCount() > meta.getPublishedPointCount();
        // 首版只在闭合或空闲定时器发布：publishedAt 初始为 0，若不要求 publishedPointCount>0，
        // 首个到达的 1 点残缺片段会因 now-0 >= interval 立即发布成 v1，随后闭合再发 v2/v3（约 3 倍写放大）。
        if (closeDebounceMs > 0) {
            if (meta.isClosed() && dirty) {
                long timerAt = now + closeDebounceMs;
                if (meta.getNextTimerAt() == 0 || timerAt < meta.getNextTimerAt()) {
                    ctx.timerService().registerProcessingTimeTimer(timerAt);
                    meta.setNextTimerAt(timerAt);
                }
            } else if (!meta.isClosed() && meta.getPublishedPointCount() > 0 && dirty
                    && now - meta.getPublishedAt() >= publishIntervalMs) {
                publish(meta, out, now, false);
            }
        } else if (meta.isClosed() || (meta.getPublishedPointCount() > 0 && dirty
                && now - meta.getPublishedAt() >= publishIntervalMs)) {
            publish(meta, out, now, false);
        }
        metaState.update(meta);
    }

    @Override
    public void onTimer(long timestamp, OnTimerContext ctx, Collector<TrailFittingRow> out) throws Exception {
        TrailMeta meta = metaState.value();
        if (meta == null) {
            return;
        }
        long now = ctx.timerService().currentProcessingTime();
        meta.setNextTimerAt(0L);

        boolean dirty = meta.getPointCount() > meta.getPublishedPointCount();
        if (dirty) {
            publish(meta, out, now, false);
        }
        if (!meta.isClosed() && now - meta.getLastUpdateProcessingTime() >= idleCloseMs) {
            meta.setClosed(true);
            meta.setClosedAt(meta.getLastPointTime());
            closedCounter.inc();
            publish(meta, out, now, false);
        }
        if (!meta.isClosed()) {
            long timerAt = now + idlePublishMs;
            ctx.timerService().registerProcessingTimeTimer(timerAt);
            meta.setNextTimerAt(timerAt);
            metaState.update(meta);
            return;
        }
        if (cleanupClosedEnabled) {
            pointsState.clear();
            dedupState.clear();
            metaState.clear();
        } else {
            metaState.update(meta);
        }
    }

    private TrailMeta newTrail(StandardEvent event) {
        TrailMeta meta = new TrailMeta();
        meta.setPlateKey(event.getPlateKey());
        meta.setPlateNumber(event.getPlateRaw());
        meta.setFirstPointUuid(event.getPointUuid());
        // cid 不在此处定型：要按 captureTime 排序后的最小 sourceKey 取锚点（见 publish 的 anchorCid），
        // 首次发布后冻结，补点/重放不再重算（67 号标识契约）。
        meta.setStartTime(event.getCaptureTime());
        meta.setLastPointTime(event.getCaptureTime());
        meta.setTrailType(0);
        return meta;
    }

    /**
     * 行程 cid 锚点：按 captureTime 升序取首点，同时间取 sourceKey 字典序最小；
     * 与到达顺序无关，因此乱序到达 / 重放得到同一 cid。
     */
    private static String anchorCid(TrailMeta meta, List<TrailPoint> points) {
        TrailPoint anchor = null;
        for (TrailPoint p : points) {
            if (p.getCaptureTime() == null) {
                continue;
            }
            if (anchor == null) {
                anchor = p;
                continue;
            }
            int cmp = p.getCaptureTime().compareTo(anchor.getCaptureTime());
            if (cmp < 0) {
                anchor = p;
            } else if (cmp == 0) {
                String ua = p.getPointUuid() == null ? "" : p.getPointUuid();
                String ub = anchor.getPointUuid() == null ? "" : anchor.getPointUuid();
                if (ua.compareTo(ub) < 0) {
                    anchor = p;
                }
            }
        }
        String key = anchor == null ? meta.getFirstPointUuid() : anchor.getPointUuid();
        return Hashing.trailCid(meta.getPlateKey(), key);
    }

    private boolean shouldSplit(TrailMeta meta, StandardEvent event) {
        return TrailSplitPolicy.shouldSplit(meta, event.getCaptureTime(), splitGapMs,
                maxDurationMs, reopenWindowMs, maxPoints);
    }

    /**
     * 是否属于「上一趟还没结束就又入场」。
     * <p>只认入场证据、且该事件时间晚于当前轨迹最后一个点——时间上「在未来」的入场
     * 不可能是补点，只能是新一趟。</p>
     */
    private boolean isSecondEntry(TrailMeta meta, StandardEvent event) {
        // 只认「独立行程起点信号」（收费站入口流水）。不能用 isEntryEvidence()：
        // FEE_RECORD（卡口计费）也是 entryEvidence，但它是行程中途的抓拍点，
        // 用它判定会把一趟正常行程切成多段（独立审核 B1）。
        if (!event.getStateType().isStandaloneEntrySignal() || meta.getEntry() == null) {
            return false;
        }
        if (meta.getPointCount() < 2 || meta.getLastPointTime() == null) {
            return false;
        }
        return event.getCaptureTime().isAfter(meta.getLastPointTime());
    }

    private boolean isTooOld(TrailMeta meta, StandardEvent event) {
        return TrailSplitPolicy.isTooOld(meta, event.getCaptureTime(), splitGapMs);
    }

    /**
     * 有序插入。绝大多数流水按时间递增到达，走 append 快路径（O(1)）；
     * 只有迟到点才读取全量点集重排（O(n)，n 受 maxPoints 限制）。
     */
    private void insertPoint(TrailMeta meta, StandardEvent event) throws Exception {
        TrailPoint point = toPoint(event);
        if (meta.getPointCount() == 0) {
            pointsState.add(point);
            meta.setStartTime(event.getCaptureTime());
            meta.setLastPointTime(event.getCaptureTime());
            meta.setFirstPointUuid(event.getPointUuid());
            meta.setPointCount(1);
            return;
        }
        if (!event.getCaptureTime().isBefore(meta.getLastPointTime())) {
            pointsState.add(point);
            meta.setLastPointTime(event.getCaptureTime());
            meta.setPointCount(meta.getPointCount() + 1);
            return;
        }
        List<TrailPoint> points = readPoints();
        int index = Collections.binarySearch(points, point, TrailPointCodec::compare);
        if (index < 0) {
            index = -index - 1;
        }
        points.add(index, point);
        pointsState.clear();
        pointsState.addAll(points);
        meta.setPointCount(points.size());
        meta.setStartTime(points.get(0).getCaptureTime());
        meta.setLastPointTime(points.get(points.size() - 1).getCaptureTime());
    }

    private TrailPoint toPoint(StandardEvent event) {
        TrailPoint point = new TrailPoint();
        point.setPointUuid(event.getPointUuid());
        point.setStateType(event.getStateType());
        point.setPlateNumber(event.getPlateRaw());
        point.setCaptureTime(event.getCaptureTime());
        point.setDirection(event.getDirection());
        point.setLocationCode(event.getLocationCode());
        point.setLocationId(event.getLocationId());
        point.setSectionCode(event.getSectionCode());
        point.setOrgCode(event.getOrgCode());
        point.setPileNo(event.getPileNo());
        point.setLon(event.getLon());
        point.setLat(event.getLat());
        point.setSpeed(event.getSpeed());
        return point;
    }

    /**
     * 出入口信息归并。同一行程可能先收到卡口流水里的入口快照、后收到入口站流水，
     * 按完整度评分保留更可信的版本，避免「后到的低质量数据覆盖高质量数据」。
     */
    private void applyEnterExit(TrailMeta meta, StandardEvent event) {
        StateType type = event.getStateType();
        Map<String, Object> p = event.getPayload();

        if (type == StateType.FEE_STATION_ENTER || type == StateType.FEE_RECORD) {
            EnterExitInfo candidate = new EnterExitInfo();
            candidate.setTime(type == StateType.FEE_STATION_ENTER
                    ? event.getCaptureTime() : parseTime(p, "entime", event.getCaptureTime()));
            candidate.setStationId(type == StateType.FEE_STATION_ENTER
                    ? str(p, "entollstationid") : str(p, "entollstationhex"));
            candidate.setStationName(str(p, "entollstationname"));
            candidate.setLaneId(str(p, "entolllaneid"));
            candidate.setVehicleClass(intVal(p, "envehicleclass"));
            candidate.setVehicleId(plateFromPayload(p, event.getPlateKey(), "envehicleid", "vehicleid", "identifyvehicleid"));
            candidate.setVehicleType(intVal(p, "envehicletype"));
            candidate.setWeight(intVal(p, "enweight"));
            candidate.setAxleCount(intVal(p, "enaxlecount"));
            candidate.setSourceStateType(type.code());
            if (meta.getEntry() == null || candidate.score() > meta.getEntry().getCompleteness()) {
                meta.setEntry(candidate);
            }
        }

        if (type == StateType.FEE_STATION_EXIT) {
            EnterExitInfo exit = new EnterExitInfo();
            exit.setTime(event.getCaptureTime());
            exit.setStationId(str(p, "extollstationid"));
            exit.setStationName(str(p, "extollstationname"));
            exit.setLaneId(str(p, "extolllaneid"));
            exit.setVehicleClass(intVal(p, "exvehicleclass"));
            exit.setVehicleId(plateFromPayload(p, event.getPlateKey(), "exvehicleid", "envehicleid", "identifyvehicleid"));
            exit.setVehicleType(intVal(p, "exvehicletype"));
            exit.setWeight(intVal(p, "exweight"));
            exit.setAxleCount(intVal(p, "enaxlecount"));
            exit.setSourceStateType(type.code());
            if (meta.getExit() == null || exit.score() > meta.getExit().getCompleteness()) {
                meta.setExit(exit);
            }
            EnterExitInfo entry = new EnterExitInfo();
            entry.setTime(parseTime(p, "entime", null));
            entry.setStationId(str(p, "entollstationid"));
            entry.setStationName(str(p, "entollstationname"));
            entry.setLaneId(str(p, "entolllaneid"));
            entry.setVehicleClass(intVal(p, "envehicleclass"));
            entry.setVehicleId(plateFromPayload(p, event.getPlateKey(), "envehicleid", "vehicleid", "identifyvehicleid"));
            entry.setVehicleType(intVal(p, "envehicletype"));
            entry.setWeight(intVal(p, "enweight"));
            entry.setAxleCount(intVal(p, "enaxlecount"));
            entry.setSourceStateType(type.code());
            if (entry.getStationId() != null && (meta.getEntry() == null
                    || entry.score() > meta.getEntry().getCompleteness())) {
                meta.setEntry(entry);
            }
        }
    }

    /**
     * 发布一版轨迹。写库是幂等 upsert，因此重复发布同一 cid 不会产生重复行。
     */
    private void publish(TrailMeta meta, Collector<TrailFittingRow> out, long now, boolean closing) throws Exception {
        List<TrailPoint> points = readPoints();
        if (points.isEmpty()) {
            return;
        }
        // 首次发布定型 cid（锚点=最早点 sourceKey），此后冻结：迟到补点即使时间更早也不改 cid。
        if (meta.getCid() == null || meta.getPublishedPointCount() == 0) {
            meta.setCid(anchorCid(meta, points));
        }
        TrailFittingRow row = new TrailFittingRow();
        row.setCid(meta.getCid());
        row.setTrailtype(meta.evaluateTrailType(trailTypePolicy, homeProvince));
        row.setPreviousExtime(meta.getPublishedExtime());
        row.setTrailpoints(TrailPointCodec.encodeAll(points));
        row.setTrailPointObjs(points);

        EnterExitInfo entry = meta.getEntry();
        if (entry != null) {
            row.setEntime(entry.getTime());
            row.setEntollstationid(entry.getStationId());
            row.setEntollstationname(entry.getStationName());
            row.setEntolllaneid(entry.getLaneId());
            row.setEnvehicleclass(entry.getVehicleClass());
            // 入口候选可能来自卡口流水（payload 无 envehicleid 字段），缺车牌时必须回退到 plateKey，
            // 否则 zdata_trail_fitting.envehicleid 为空，API 按车牌 WHERE envehicleid=? 永远查不到。
            row.setEnvehicleid(entry.getVehicleId() != null && !entry.getVehicleId().isEmpty()
                    ? entry.getVehicleId() : meta.getPlateKey());
            row.setEnvehicletype(entry.getVehicleType());
            row.setEnweight(entry.getWeight());
            row.setEnaxlecount(entry.getAxleCount());
        } else {
            // 无入口证据（入口设备故障 / 补传超窗口 / 只抓到门架的跨省行程）时，车牌仍必须落库。
            // 否则轨迹行 envehicleid 为 NULL，而 API 的按车牌查轨迹是 `WHERE envehicleid = ?`
            // （ZdataTrailTracksMapper.xml:140），这批轨迹会"写了但永远查不到"。
            // plateKey 就是规范化后的车牌，与 API 侧 `t.envehicleid plateKey` 同一语义。
            row.setEnvehicleid(meta.getPlateKey());
        }
        EnterExitInfo exit = meta.getExit();
        if (exit != null) {
            row.setExtime(exit.getTime());
            row.setExtollstationid(exit.getStationId());
            row.setExtollstationname(exit.getStationName());
            row.setExtolllaneid(exit.getLaneId());
            row.setExvehicleclass(exit.getVehicleClass());
            row.setExvehicleid(exit.getVehicleId() != null && !exit.getVehicleId().isEmpty()
                    ? exit.getVehicleId() : meta.getPlateKey());
            row.setExvehicletype(exit.getVehicleType());
            row.setExweight(exit.getWeight());
        }
        Instant extime = meta.effectiveExitTime();
        row.setExtime(extime);
        if (exit == null) {
            // 未闭合行程没有出口站，extime 取最后一点时间以落入正确日分区
            row.setTrailtype(0);
        }
        out.collect(row);
        publishedCounter.inc();
        meta.setPublishedAt(now);
        meta.setPublishedPointCount(points.size());
        meta.setPublishedExtime(extime);
        if (closing) {
            LOG.debug("轨迹闭合发布: cid={}, points={}, type={}", meta.getCid(), points.size(), row.getTrailtype());
        }
    }

    private List<TrailPoint> readPoints() throws Exception {
        List<TrailPoint> points = new ArrayList<TrailPoint>();
        for (TrailPoint point : pointsState.get()) {
            points.add(point);
        }
        return points;
    }

    private void resetPoints() throws Exception {
        pointsState.clear();
    }

    private void emitLate(Context ctx, StandardEvent event, String code, String message) {
        DlqRecord dlq = new DlqRecord();
        dlq.setRawMessage(event.getEventId());
        dlq.setKafkaTopic(event.getKafkaTopic());
        dlq.setKafkaPartition(event.getKafkaPartition());
        dlq.setKafkaOffset(event.getKafkaOffset());
        dlq.setStateType(event.getStateType().code());
        dlq.setEventId(event.getEventId());
        dlq.setErrorCode(code);
        dlq.setErrorMessage(message + " (plate=" + event.getPlateRaw() + ", time=" + event.getCaptureTime() + ")");
        dlq.setFailedAt(System.currentTimeMillis());
        dlq.setJobVersion("trail-job-1.0.0");
        ctx.output(LATE_TAG, dlq);
    }

    /** 按候选键顺序取非空车牌；全空时回退到 Kafka 分组键 plateKey（规范化车牌）。 */
    static String plateFromPayload(Map<String, Object> payload, String plateKey, String... keys) {
        for (String key : keys) {
            String v = strValue(payload, key);
            if (v != null && !v.isEmpty()) {
                return v;
            }
        }
        return plateKey;
    }

    private static String strValue(Map<String, Object> payload, String key) {
        Object value = payload.get(key);
        if (value == null) {
            for (Map.Entry<String, Object> entry : payload.entrySet()) {
                if (entry.getKey().equalsIgnoreCase(key)) {
                    value = entry.getValue();
                    break;
                }
            }
        }
        if (value == null) {
            return null;
        }
        String text = String.valueOf(value).trim();
        return text.isEmpty() || "null".equalsIgnoreCase(text) ? null : text;
    }

    private String str(Map<String, Object> payload, String key) {
        Object value = payload.get(key);
        if (value == null) {
            for (Map.Entry<String, Object> entry : payload.entrySet()) {
                if (entry.getKey().equalsIgnoreCase(key)) {
                    value = entry.getValue();
                    break;
                }
            }
        }
        if (value == null) {
            return null;
        }
        String text = String.valueOf(value).trim();
        return text.isEmpty() || "null".equalsIgnoreCase(text) ? null : text;
    }

    private Integer intVal(Map<String, Object> payload, String key) {
        String value = str(payload, key);
        if (value == null) {
            return null;
        }
        try {
            return (int) Double.parseDouble(value);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private Instant parseTime(Map<String, Object> payload, String key, Instant fallback) {
        String value = str(payload, key);
        Instant parsed = value == null ? null : TimeSupport.parse(value);
        return parsed == null ? fallback : parsed;
    }
}

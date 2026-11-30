package com.ruoyi.base.flink.aggregate;

import com.ruoyi.base.flink.model.ActiveTrail;
import com.ruoyi.base.flink.model.PendingEvent;
import com.ruoyi.base.flink.model.StandardTrafficEvent;
import com.ruoyi.base.flink.model.TrailPoint;
import com.ruoyi.base.flink.model.TrailVersion;
import com.ruoyi.base.flink.model.TrafficOperation;
import com.ruoyi.base.flink.normalize.TimeNormalizer;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.UUID;

/**
 * 轨迹聚合核心算法（与 Flink 运行时解耦，便于单测覆盖边界）。
 *
 * <p>规则：</p>
 * <ol>
 *   <li>同一车牌维护一条 OPEN 轨迹；</li>
 *   <li>新点严格晚于末点 7 天 -> 关闭旧轨迹并新建；</li>
 *   <li>晚于末点且未超过 7 天 -> 直接追加发布 APPEND；</li>
 *   <li>早于末点但在乱序容忍窗口内 -> 立即有序插入并发布 LATE_EVENT；</li>
 *   <li>更早但仍落在当前轨迹 7 天窗口内 -> 进入待处理队列，60 秒后批量合并；</li>
 *   <li>删除操作（CDC/旧信封 DELETE）按 pointUuid 撤销并发布 CORRECTION；</li>
 *   <li>完全落在窗口外的点 -> LATE DLQ，不强行塞入轨迹。</li>
 * </ol>
 */
public class TrailAggregator implements Serializable {

    private static final long serialVersionUID = 1L;

    private final long gapMs;
    private final long lateToleranceMs;
    private final int maxPointsPerTrail;

    /**
     * 版本创建时间单调递增（同一 subtask 内）。Redis CAS 对不同 trajectoryId
     * 依赖该时间判断新旧，若两个版本落在同一毫秒会导致新行程被旧行程挡住。
     */
    private long lastVersionTime;

    public TrailAggregator(long gapMs, long lateToleranceMs, int maxPointsPerTrail) {
        this.gapMs = gapMs;
        this.lateToleranceMs = lateToleranceMs;
        this.maxPointsPerTrail = maxPointsPerTrail;
    }

    public static class MergeResult {
        private ActiveTrail trail;
        private final List<TrailVersion> versions = new ArrayList<>();
        private PendingEvent pending;
        private String lateReason;
        private String overflowReason;

        public boolean hasVersions() {
            return !versions.isEmpty();
        }

        public boolean needsPending() {
            return pending != null;
        }

        public boolean isLate() {
            return lateReason != null;
        }

        public boolean isOverflow() {
            return overflowReason != null;
        }

        public ActiveTrail getTrail() {
            return trail;
        }

        public List<TrailVersion> getVersions() {
            return versions;
        }

        public PendingEvent getPending() {
            return pending;
        }

        public String getLateReason() {
            return lateReason;
        }

        public String getOverflowReason() {
            return overflowReason;
        }
    }

    /** 处理单个事件（入站即时路径）。 */
    public MergeResult process(ActiveTrail current, StandardTrafficEvent event, long now) {
        MergeResult result = new MergeResult();
        if (current == null || current.getPoints().isEmpty()) {
            if (event.getOperation() != null && event.getOperation().isDelete()) {
                result.lateReason = "删除事件未找到对应轨迹点: " + event.getPointUuid();
                return result;
            }
            ActiveTrail trail = newTrail(event, now);
            trail.upsertPoint(toPoint(event));
            result.trail = trail;
            result.versions.add(buildVersion(trail, TrailVersion.REASON_INITIAL, false, now));
            return result;
        }

        if (event.getOperation() != null && event.getOperation().isDelete()) {
            if (!current.containsPoint(event.getPointUuid())) {
                result.trail = current;
                result.lateReason = "删除事件对应的轨迹点不在当前轨迹: " + event.getPointUuid();
                return result;
            }
            current.removePoint(event.getPointUuid());
            boolean empty = current.getPoints().isEmpty();
            result.trail = empty ? null : current;
            result.versions.add(buildVersion(current, TrailVersion.REASON_CORRECTION, empty, now));
            return result;
        }

        long eventTime = event.getCaptureTime();
        if (eventTime > current.getLastPointTime()) {
            if (eventTime - current.getLastPointTime() > gapMs) {
                result.versions.add(buildVersion(current, TrailVersion.REASON_GAP_CLOSE, true, now));
                ActiveTrail next = newTrail(event, now);
                next.upsertPoint(toPoint(event));
                result.trail = next;
                result.versions.add(buildVersion(next, TrailVersion.REASON_INITIAL, false, now));
                return result;
            }
            if (!append(current, event, result)) {
                return result;
            }
            result.trail = current;
            result.versions.add(buildVersion(current, TrailVersion.REASON_APPEND, false, now));
            return result;
        }

        long lateness = current.getLastPointTime() - eventTime;
        if (lateness <= lateToleranceMs) {
            if (!append(current, event, result)) {
                return result;
            }
            result.trail = current;
            result.versions.add(buildVersion(current, TrailVersion.REASON_LATE_EVENT, false, now));
            return result;
        }

        if (eventTime >= current.getStartTime() - gapMs) {
            result.trail = current;
            result.pending = new PendingEvent(event, now);
            return result;
        }

        result.trail = current;
        result.lateReason = "事件时间早于当前轨迹 7 天窗口: eventTime=" + eventTime
                + ", trailStart=" + current.getStartTime();
        return result;
    }

    /** 60 秒定时器批量合并待处理队列。 */
    public FlushResult flush(ActiveTrail current, List<PendingEvent> pendingEvents,
                             long now, int maxRetry) {
        FlushResult result = new FlushResult();
        if (pendingEvents == null || pendingEvents.isEmpty()) {
            result.trail = current;
            return result;
        }
        List<PendingEvent> ordered = new ArrayList<>(pendingEvents);
        ordered.sort(Comparator
                .comparingLong((PendingEvent p) -> p.getEvent().getCaptureTime())
                .thenComparingInt(p -> p.getEvent().getStateTypePriority()));

        ActiveTrail trail = current;
        boolean changed = false;
        for (PendingEvent pending : ordered) {
            StandardTrafficEvent event = pending.getEvent();
            pending.setRetryCount(pending.getRetryCount() + 1);
            pending.setLastRetryTime(now);

            if (trail == null || trail.getPoints().isEmpty()) {
                if (event.getOperation() != null && event.getOperation().isDelete()) {
                    result.late.add(lateRecord(event, "删除事件未找到对应轨迹点"));
                    continue;
                }
                trail = newTrail(event, now);
                trail.upsertPoint(toPoint(event));
                changed = true;
                continue;
            }

            if (event.getOperation() != null && event.getOperation().isDelete()) {
                if (trail.removePoint(event.getPointUuid())) {
                    changed = true;
                } else if (pending.getRetryCount() >= maxRetry) {
                    result.late.add(lateRecord(event, "删除重试超过上限仍未匹配"));
                } else {
                    result.remaining.add(pending);
                }
                continue;
            }

            long eventTime = event.getCaptureTime();
            if (eventTime > trail.getLastPointTime() && eventTime - trail.getLastPointTime() > gapMs) {
                // 队列中出现了明显更晚的新行程：先关闭旧轨迹，新点作为新轨迹起点
                result.versions.add(buildVersion(trail, TrailVersion.REASON_GAP_CLOSE, true, now));
                trail = newTrail(event, now);
                trail.addPoint(toPoint(event));
                changed = true;
                continue;
            }
            if (eventTime < trail.getStartTime() - gapMs) {
                result.late.add(lateRecord(event, "待处理事件超出当前轨迹 7 天窗口"));
                continue;
            }
            if (trail.getPoints().size() >= maxPointsPerTrail) {
                result.overflow.add(event);
                continue;
            }
            trail.upsertPoint(toPoint(event));
            changed = true;
        }

        if (changed && trail != null) {
            result.versions.add(buildVersion(trail, TrailVersion.REASON_FLUSH, false, now));
        }
        result.trail = trail;
        return result;
    }

    public static class FlushResult {
        private ActiveTrail trail;
        private final List<TrailVersion> versions = new ArrayList<>();
        private final List<PendingEvent> remaining = new ArrayList<>();
        private final List<StandardTrafficEvent> late = new ArrayList<>();
        private final List<StandardTrafficEvent> overflow = new ArrayList<>();

        public ActiveTrail getTrail() {
            return trail;
        }

        public List<TrailVersion> getVersions() {
            return versions;
        }

        public List<PendingEvent> getRemaining() {
            return remaining;
        }

        public List<StandardTrafficEvent> getLate() {
            return late;
        }

        public List<StandardTrafficEvent> getOverflow() {
            return overflow;
        }
    }

    private boolean append(ActiveTrail trail, StandardTrafficEvent event, MergeResult result) {
        if (trail.getPoints().size() >= maxPointsPerTrail && event.getOperation() != TrafficOperation.UPDATE) {
            result.trail = trail;
            result.overflowReason = "轨迹点数超过上限 " + maxPointsPerTrail;
            return false;
        }
        if (event.getOperation() == TrafficOperation.UPDATE) {
            trail.upsertPoint(toPoint(event));
        } else {
            trail.addPoint(toPoint(event));
        }
        return true;
    }

    /** 长时间无新点：关闭当前轨迹，使 GaussDB historical/latest 行在合理时间内可见。 */
    public TrailVersion close(ActiveTrail trail, long now, String reason) {
        if (trail == null || trail.getPoints().isEmpty()) {
            return null;
        }
        return buildVersion(trail, reason, true, now);
    }

    public ActiveTrail newTrail(StandardTrafficEvent event, long now) {
        ActiveTrail trail = new ActiveTrail();
        // 由首个轨迹点确定性生成：checkpoint/savepoint 重放时同一行程得到同一 trajectoryId，
        // 配合 GaussDB version_uuid / outbox event_id 的幂等键避免重复写入。
        String seed = "trail|" + event.getPlateKey() + "|"
                + (event.getPointUuid() == null ? event.getEventId() : event.getPointUuid());
        trail.setTrajectoryId(deterministicId(seed));
        trail.setPlateKey(event.getPlateKey());
        trail.setStartTime(event.getCaptureTime());
        trail.setEndTime(event.getCaptureTime());
        trail.setLastPointTime(event.getCaptureTime());
        trail.setVersionNo(0L);
        trail.setLifecycle(ActiveTrail.OPEN);
        trail.setCreatedAt(now);
        return trail;
    }

    public TrailVersion buildVersion(ActiveTrail trail, String reason, boolean closed, long now) {
        trail.setComplete(isComplete(trail));
        trail.setVersionNo(trail.getVersionNo() + 1);
        // 版本 UUID = hash(trajectoryId, versionNo)：重放同一版本不会生成新 UUID
        String versionUuid = deterministicId("version|" + trail.getTrajectoryId() + "|" + trail.getVersionNo());
        TrailVersion version = new TrailVersion();
        version.setTrajectoryId(trail.getTrajectoryId());
        version.setVersionUuid(versionUuid);
        version.setVersionNo(trail.getVersionNo());
        version.setSupersedesVersionUuid(trail.getLastVersionUuid());
        version.setPlateKey(trail.getPlateKey());
        version.setType(trail.isComplete() ? 1 : 0);
        version.setPointCount(trail.getPoints().size());
        long[] fitting = fittingBounds(trail);
        version.setEnterTime(fitting[0]);
        version.setExitTime(fitting[1]);
        version.setPoints(new ArrayList<>(trail.getPoints()));
        version.setVersionReason(reason);
        long versionTime = Math.max(now, lastVersionTime + 1);
        lastVersionTime = versionTime;
        version.setCreatedAt(versionTime);
        version.setClosed(closed);
        trail.setLastVersionUuid(versionUuid);
        trail.setLifecycle(closed ? ActiveTrail.CLOSED : ActiveTrail.OPEN);
        return version;
    }

    /**
     * 拟合表的 entime/extime 必须取“出入口事件时间”，不能简单取首末抓拍点。
     *
     * <p>优先顺序：</p>
     * <ol>
     *   <li>FeeStationEnter 点时间 / FeeStationExit 点时间；</li>
     *   <li>出口流水携带的 entime/extime 属性（单车牌双字段流水）；</li>
     *   <li>回退到轨迹首末点时间。</li>
     * </ol>
     */
    long[] fittingBounds(ActiveTrail trail) {
        long enter = Long.MAX_VALUE;
        long exit = Long.MIN_VALUE;
        TrailPoint enterPoint = null;
        TrailPoint exitPoint = null;
        for (TrailPoint point : trail.getPoints()) {
            if ("FeeStationEnter".equals(point.getStateType())
                    && (enterPoint == null || point.getCaptureTime() < enterPoint.getCaptureTime())) {
                enterPoint = point;
            }
            if ("FeeStationExit".equals(point.getStateType())
                    && (exitPoint == null || point.getCaptureTime() > exitPoint.getCaptureTime())) {
                exitPoint = point;
            }
        }
        if (enterPoint != null) {
            enter = enterPoint.getCaptureTime();
        }
        if (exitPoint != null) {
            exit = exitPoint.getCaptureTime();
        }
        if (exitPoint != null && enter == Long.MAX_VALUE) {
            long fromAttr = TimeNormalizer.parse(exitPoint.attribute("entime"));
            if (fromAttr > 0) {
                enter = fromAttr;
            }
        }
        if (enterPoint != null && exit == Long.MIN_VALUE) {
            long fromAttr = TimeNormalizer.parse(enterPoint.attribute("extime"));
            if (fromAttr > 0) {
                exit = fromAttr;
            }
        }
        if (enter == Long.MAX_VALUE) {
            enter = trail.getStartTime();
        }
        if (exit == Long.MIN_VALUE) {
            exit = trail.getEndTime();
        }
        return new long[]{enter, exit};
    }

    /**
     * 完整轨迹判定（业务项 D6 的可运行初版）：
     * 入口证据 = FeeStationEnter；出口证据 = FeeStationExit；且入口时间早于出口时间。
     * 只有抓拍点或单边收费流水一律 INCOMPLETE（trailtype=0）。
     */
    public boolean isComplete(ActiveTrail trail) {
        boolean hasEnter = false;
        boolean hasExit = false;
        long enterTime = Long.MAX_VALUE;
        long exitTime = Long.MIN_VALUE;
        for (TrailPoint point : trail.getPoints()) {
            String type = point.getStateType();
            if ("FeeStationEnter".equals(type)) {
                hasEnter = true;
                enterTime = Math.min(enterTime, point.getCaptureTime());
            }
            if ("FeeStationExit".equals(type)) {
                hasExit = true;
                exitTime = Math.max(exitTime, point.getCaptureTime());
            }
        }
        return hasEnter && hasExit && enterTime < exitTime;
    }

    private String deterministicId(String seed) {
        return UUID.nameUUIDFromBytes(seed.getBytes(java.nio.charset.StandardCharsets.UTF_8))
                .toString().replace("-", "");
    }

    private TrailPoint toPoint(StandardTrafficEvent event) {
        TrailPoint point = new TrailPoint();
        point.setPointUuid(event.getPointUuid());
        point.setStateType(event.getStateType());
        point.setCaptureTime(event.getCaptureTime());
        point.setDirection(event.getDirection());
        point.setLocationCode(event.getLocationCode());
        point.setLocationId(event.getLocationId());
        point.setPlateNumber(event.getPlateKey());
        point.setRoadCode(event.getRoadCode());
        point.setSectionCode(event.getSectionCode());
        point.setOrgCode(event.getOrgCode());
        point.setPileNo(event.getPileNo());
        point.setLon(event.getLon());
        point.setLat(event.getLat());
        point.setSortPriority(event.getStateTypePriority());
        if (event.getAttributes() != null) {
            point.setAttributes(new java.util.HashMap<>(event.getAttributes()));
        }
        return point;
    }

    private StandardTrafficEvent lateRecord(StandardTrafficEvent event, String reason) {
        StandardTrafficEvent copy = event;
        copy.addQualityFlag("late:" + reason);
        return copy;
    }
}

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
 * 轨迹聚合核心算法（与 Flink 运行时解耦）。
 */
public class TrailAggregator implements Serializable {

    private static final long serialVersionUID = 1L;

    private final long gapMs;
    private final long lateToleranceMs;
    private final int maxPointsPerTrail;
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

    public FlushResult flush(ActiveTrail current, List<PendingEvent> pendingEvents,
                             long now, int maxRetry) {
        FlushResult result = new FlushResult();
        if (pendingEvents == null || pendingEvents.isEmpty()) {
            result.trail = current;
            return result;
        }
        List<PendingEvent> ordered = new ArrayList<>(pendingEvents);
        ordered.sort(Comparator.comparingLong((PendingEvent p) -> p.getEvent().getCaptureTime())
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
                result.versions.add(buildVersion(trail, TrailVersion.REASON_GAP_CLOSE, true, now));
                trail = newTrail(event, now);
                trail.upsertPoint(toPoint(event));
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
        if (trail.getPoints().size() >= maxPointsPerTrail
                && event.getOperation() != TrafficOperation.UPDATE) {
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

    public TrailVersion close(ActiveTrail trail, long now, String reason) {
        if (trail == null || trail.getPoints().isEmpty()) {
            return null;
        }
        return buildVersion(trail, reason, true, now);
    }

    public ActiveTrail newTrail(StandardTrafficEvent event, long now) {
        ActiveTrail trail = new ActiveTrail();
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
        event.addQualityFlag("late:" + reason);
        return event;
    }
}

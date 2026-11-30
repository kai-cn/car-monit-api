package com.ruoyi.base.flink.aggregate;

import com.ruoyi.base.flink.model.ActiveTrail;
import com.ruoyi.base.flink.model.PendingEvent;
import com.ruoyi.base.flink.model.StandardTrafficEvent;
import com.ruoyi.base.flink.model.TrailVersion;
import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TrailAggregatorTest {

    private static final long MINUTE = 60_000L;
    private static final long DAY = 24L * 60L * MINUTE;

    private final TrailAggregator aggregator = new TrailAggregator(7L * DAY, 2L * MINUTE, 20_000);

    @Test
    void firstEventCreatesTrailAndInitialVersion() {
        StandardTrafficEvent event = event("赣A12345", 1_700_000_000_000L, "GantryCapture");
        TrailAggregator.MergeResult result = aggregator.process(null, event, event.getCaptureTime());

        assertNotNull(result.getTrail());
        assertEquals(1, result.getVersions().size());
        TrailVersion version = result.getVersions().get(0);
        assertEquals(TrailVersion.REASON_INITIAL, version.getVersionReason());
        assertEquals(1, version.getPointCount());
        assertEquals("赣A12345", version.getPlateKey());
        assertEquals(1, version.getVersionNo());
    }

    @Test
    void inOrderEventAppendsWithinSevenDays() {
        StandardTrafficEvent first = event("赣A12345", 1_700_000_000_000L, "GantryCapture");
        ActiveTrail trail = aggregator.process(null, first, first.getCaptureTime()).getTrail();

        StandardTrafficEvent second = event("赣A12345",
                first.getCaptureTime() + 7 * DAY, "FeeRecord");
        TrailAggregator.MergeResult result = aggregator.process(trail, second, System.currentTimeMillis());

        assertTrue(result.hasVersions());
        assertFalse(result.isLate());
        assertEquals(TrailVersion.REASON_APPEND, result.getVersions().get(0).getVersionReason());
        assertEquals(2, result.getTrail().getPoints().size());
        assertEquals(2, result.getVersions().get(0).getVersionNo());
    }

    @Test
    void gapLargerThanSevenDaysClosesAndStartsNewTrail() {
        StandardTrafficEvent first = event("赣A12345", 1_700_000_000_000L, "GantryCapture");
        ActiveTrail trail = aggregator.process(null, first, first.getCaptureTime()).getTrail();
        String oldTrajectoryId = trail.getTrajectoryId();

        StandardTrafficEvent later = event("赣A12345",
                first.getCaptureTime() + 7 * DAY + 1, "FeeRecord");
        TrailAggregator.MergeResult result = aggregator.process(trail, later, System.currentTimeMillis());

        assertEquals(2, result.getVersions().size());
        assertEquals(TrailVersion.REASON_GAP_CLOSE, result.getVersions().get(0).getVersionReason());
        assertTrue(result.getVersions().get(0).isClosed());
        assertEquals(TrailVersion.REASON_INITIAL, result.getVersions().get(1).getVersionReason());
        assertFalse(oldTrajectoryId.equals(result.getTrail().getTrajectoryId()));
    }

    @Test
    void lateEventWithinToleranceIsInsertedInOrder() {
        StandardTrafficEvent first = event("赣A12345", 1_700_000_000_000L, "GantryCapture");
        ActiveTrail trail = aggregator.process(null, first, first.getCaptureTime()).getTrail();
        StandardTrafficEvent end = event("赣A12345", first.getCaptureTime() + 10 * MINUTE, "FeeRecord");
        trail = aggregator.process(trail, end, System.currentTimeMillis()).getTrail();

        StandardTrafficEvent late = event("赣A12345", first.getCaptureTime() + 9 * MINUTE, "StationCapture");
        TrailAggregator.MergeResult result = aggregator.process(trail, late, System.currentTimeMillis());

        assertEquals(TrailVersion.REASON_LATE_EVENT, result.getVersions().get(0).getVersionReason());
        List<Long> times = new ArrayList<>();
        for (int i = 0; i < result.getTrail().getPoints().size(); i++) {
            times.add(result.getTrail().getPoints().get(i).getCaptureTime());
        }
        assertTrue(times.get(0) <= times.get(1) && times.get(1) <= times.get(2));
    }

    @Test
    void eventOlderThanToleranceGoesToPendingAndFlushMerges() {
        StandardTrafficEvent first = event("赣A12345", 1_700_000_000_000L, "GantryCapture");
        ActiveTrail trail = aggregator.process(null, first, first.getCaptureTime()).getTrail();
        StandardTrafficEvent end = event("赣A12345", first.getCaptureTime() + 10 * MINUTE, "FeeRecord");
        trail = aggregator.process(trail, end, System.currentTimeMillis()).getTrail();

        StandardTrafficEvent late = event("赣A12345", first.getCaptureTime() + 5 * MINUTE, "StationCapture");
        TrailAggregator.MergeResult result = aggregator.process(trail, late, System.currentTimeMillis());

        assertTrue(result.needsPending());
        assertTrue(result.getVersions().isEmpty());

        PendingEvent pending = result.getPending();
        TrailAggregator.FlushResult flushResult = aggregator.flush(
                trail, Collections.singletonList(pending), System.currentTimeMillis(), 5);
        assertEquals(1, flushResult.getVersions().size());
        assertEquals(TrailVersion.REASON_FLUSH, flushResult.getVersions().get(0).getVersionReason());
        assertEquals(3, flushResult.getTrail().getPoints().size());
    }

    @Test
    void eventOutsideSevenDayWindowIsLate() {
        StandardTrafficEvent first = event("赣A12345", 1_700_000_000_000L, "GantryCapture");
        ActiveTrail trail = aggregator.process(null, first, first.getCaptureTime()).getTrail();

        StandardTrafficEvent tooOld = event("赣A12345",
                first.getCaptureTime() - 8 * DAY, "FeeRecord");
        TrailAggregator.MergeResult result = aggregator.process(trail, tooOld, System.currentTimeMillis());

        assertTrue(result.isLate());
    }

    @Test
    void deleteRemovesPointAndPublishesCorrection() {
        StandardTrafficEvent first = event("赣A12345", 1_700_000_000_000L, "GantryCapture");
        ActiveTrail trail = aggregator.process(null, first, first.getCaptureTime()).getTrail();
        StandardTrafficEvent second = event("赣A12345",
                first.getCaptureTime() + 5 * MINUTE, "FeeRecord");
        trail = aggregator.process(trail, second, System.currentTimeMillis()).getTrail();

        StandardTrafficEvent delete = event("赣A12345", second.getCaptureTime(), "FeeRecord");
        delete.setPointUuid(second.getPointUuid());
        delete.setOperation(com.ruoyi.base.flink.model.TrafficOperation.DELETE);

        TrailAggregator.MergeResult result = aggregator.process(trail, delete, System.currentTimeMillis());
        assertEquals(TrailVersion.REASON_CORRECTION, result.getVersions().get(0).getVersionReason());
        assertEquals(1, result.getTrail().getPoints().size());
        assertFalse(result.getVersions().get(0).isClosed());
    }

    @Test
    void fittingBoundsUseStationEventsNotFirstLastGantry() {
        long base = 1_700_000_000_000L;
        StandardTrafficEvent before = event("赣A12345", base - 10 * MINUTE, "GantryCapture");
        StandardTrafficEvent enter = event("赣A12345", base, "FeeStationEnter");
        StandardTrafficEvent gantry = event("赣A12345", base + 10 * MINUTE, "GantryCapture");
        StandardTrafficEvent exit = event("赣A12345", base + 60 * MINUTE, "FeeStationExit");
        StandardTrafficEvent after = event("赣A12345", base + 70 * MINUTE, "GantryCapture");

        ActiveTrail trail = aggregator.process(null, before, base).getTrail();
        trail = aggregator.process(trail, enter, base).getTrail();
        trail = aggregator.process(trail, gantry, base).getTrail();
        trail = aggregator.process(trail, exit, base).getTrail();
        trail = aggregator.process(trail, after, base).getTrail();

        TrailVersion version = aggregator.buildVersion(trail, TrailVersion.REASON_GAP_CLOSE,
                true, base + 1000);
        assertEquals(base, version.getEnterTime(), "entime 应取入口事件时间");
        assertEquals(base + 60 * MINUTE, version.getExitTime(), "extime 应取出口事件时间");
        assertEquals(5, version.getPointCount());
    }

    @Test
    void trajectoryAndVersionIdsAreStableAcrossReplay() {
        long base = 1_700_000_000_000L;
        List<StandardTrafficEvent> events = new ArrayList<>();
        events.add(event("赣A12345", base, "GantryCapture", "p1"));
        events.add(event("赣A12345", base + MINUTE, "FeeRecord", "p2"));
        events.add(event("赣A12345", base + 2 * MINUTE, "GantryCapture", "p3"));

        TrailAggregator first = new TrailAggregator(7L * DAY, 2L * MINUTE, 20_000);
        TrailAggregator replay = new TrailAggregator(7L * DAY, 2L * MINUTE, 20_000);

        List<String> firstIds = new ArrayList<>();
        List<String> replayIds = new ArrayList<>();
        ActiveTrail trail = null;
        for (StandardTrafficEvent event : events) {
            TrailAggregator.MergeResult r = first.process(trail, event, base + 10_000);
            trail = r.getTrail();
            for (TrailVersion v : r.getVersions()) {
                firstIds.add(v.getTrajectoryId() + ":" + v.getVersionNo() + ":" + v.getVersionUuid());
            }
        }
        trail = null;
        for (StandardTrafficEvent event : events) {
            TrailAggregator.MergeResult r = replay.process(trail, event, base + 20_000);
            trail = r.getTrail();
            for (TrailVersion v : r.getVersions()) {
                replayIds.add(v.getTrajectoryId() + ":" + v.getVersionNo() + ":" + v.getVersionUuid());
            }
        }
        assertEquals(firstIds, replayIds, "同一输入重放应得到相同的 trajectoryId/versionUuid");
    }

    @Test
    void completeFlagRequiresEnterAndExitEvidence() {
        StandardTrafficEvent enter = event("赣A12345", 1_700_000_000_000L, "FeeStationEnter");
        ActiveTrail trail = aggregator.process(null, enter, enter.getCaptureTime()).getTrail();
        assertEquals(0, aggregator.buildVersion(trail, TrailVersion.REASON_APPEND,
                false, System.currentTimeMillis()).getType());

        StandardTrafficEvent exit = event("赣A12345",
                enter.getCaptureTime() + 60 * MINUTE, "FeeStationExit");
        TrailAggregator.MergeResult result = aggregator.process(trail, exit, System.currentTimeMillis());
        assertEquals(1, result.getVersions().get(0).getType());
    }

    private StandardTrafficEvent event(String plate, long time, String stateType) {
        return event(plate, time, stateType, UUID.randomUUID().toString().replace("-", ""));
    }

    private StandardTrafficEvent event(String plate, long time, String stateType, String pointUuid) {
        StandardTrafficEvent event = new StandardTrafficEvent();
        event.setEventId(stateType + ":" + time + ":" + pointUuid);
        event.setPointUuid(pointUuid);
        event.setPlateKey(plate);
        event.setPlateRaw(plate);
        event.setPlateCore(plate);
        event.setStateType(stateType);
        event.setCaptureTime(time);
        event.setIngestTime(time);
        event.setStateTypePriority(50);
        event.setLocationCode("gantryip:1.2.3.4");
        return event;
    }
}

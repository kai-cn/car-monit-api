package com.ruoyi.base.flink.aggregate;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.model.LocationInfo;
import com.ruoyi.base.flink.model.TrafficEvent;
import com.ruoyi.base.flink.model.TrailVersion;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TrailAggregatorTest {

    private TrailJobConfig config;
    private TrailAggregator aggregator;
    private LocationInfo station;
    private LocationInfo gantry;

    @BeforeEach
    void setUp() {
        config = new TrailJobConfig();
        config.setMaxPointsPerTrail(5000);
        aggregator = new TrailAggregator(config);
        station = location("station:T001", "T001", "station", "116.3", "28.3");
        gantry = location("gantry:G001", "G001", "gantry", "116.2", "28.2");
    }

    @Test
    void appendCreatesIncrementalVersions() {
        TrailState state = new TrailState();
        long base = 1_700_000_000_000L;
        TrafficEvent enter = event("e1", "赣A12345", "FeeStationEnter", "station:T001", base);
        TrafficEvent g1 = event("g1", "赣A12345", "GantryCapture", "gantry:G001", base + 600_000L);
        TrafficEvent exit = event("x1", "赣A12345", "FeeStationExit", "station:T001", base + 3_600_000L);

        TrailVersion v1 = aggregator.append(state, enter, station, 1L, 0);
        TrailVersion v2 = aggregator.append(state, g1, gantry, 1L, 0);
        TrailVersion v3 = aggregator.append(state, exit, station, 1L, 0);

        assertNotNull(v1);
        assertEquals(1, v1.getVersionNo());
        assertEquals(3, v3.pointCount());
        assertEquals("APPEND", v3.getVersionReason());
        assertEquals(base, v3.getEnterTime());
        assertEquals(base + 3_600_000L, v3.getExitTime());
        assertEquals(1, v3.getTrailType());
        assertEquals(v2.getVersionUuid(), v3.getSupersedesVersionUuid());
        assertEquals(aggregator.md5(v3.getTrajectoryId() + "|" + v3.getVersionNo()), v3.getVersionUuid());
    }

    @Test
    void duplicatePointIsIgnored() {
        TrailState state = new TrailState();
        TrafficEvent enter = event("e1", "赣A12345", "FeeStationEnter", "station:T001", 1_700_000_000_000L);
        assertNotNull(aggregator.append(state, enter, station, 1L, 0));
        assertNull(aggregator.append(state, enter, station, 1L, 0));
    }

    @Test
    void correctionEmitsCorrectionReason() {
        TrailState state = new TrailState();
        TrafficEvent enter = event("e1", "赣A12345", "FeeStationEnter", "station:T001", 1_700_000_000_000L);
        aggregator.append(state, enter, station, 1L, 0);
        TrafficEvent corrected = event("e1", "赣A12345", "FeeStationEnter", "station:T001",
                1_700_000_000_000L + 1);
        TrailVersion version = aggregator.append(state, corrected, station, 1L, 0);
        assertNotNull(version);
        assertEquals("CORRECTION", version.getVersionReason());
    }

    @Test
    void sevenDaySplitStartsNewTrajectory() {
        TrailState state = new TrailState();
        long base = 1_700_000_000_000L;
        TrafficEvent first = event("e1", "赣A12345", "FeeStationEnter", "station:T001", base);
        aggregator.append(state, first, station, 1L, 0);
        String firstId = state.getTrajectoryId();
        TrafficEvent later = event("e2", "赣A12345", "GantryCapture", "gantry:G001",
                base + TrailAggregator.TRAIL_SPLIT_MS + 1000L);
        TrailVersion version = aggregator.append(state, later, gantry, 1L, 0);
        assertNotNull(version);
        assertTrue(!firstId.equals(state.getTrajectoryId()));
        assertEquals(1, version.pointCount());
    }

    @Test
    void closeEmitsIdleCloseAndEmptyTrailIgnored() {
        TrailState state = new TrailState();
        assertNull(aggregator.close(state, 0));
        TrafficEvent enter = event("e1", "赣A12345", "FeeStationEnter", "station:T001", 1_700_000_000_000L);
        aggregator.append(state, enter, station, 1L, 0);
        TrailVersion closed = aggregator.close(state, 0);
        assertNotNull(closed);
        assertEquals("IDLE_CLOSE", closed.getVersionReason());
    }

    @Test
    void pointsAreSortedByTime() {
        TrailState state = new TrailState();
        long base = 1_700_000_000_000L;
        aggregator.append(state, event("e1", "赣A12345", "FeeStationEnter", "station:T001", base), station, 1L, 0);
        aggregator.append(state, event("g2", "赣A12345", "GantryCapture", "gantry:G001", base + 20 * 60_000L), gantry, 1L, 0);
        TrailVersion version = aggregator.append(state,
                event("g1", "赣A12345", "FeeRecord", "gantry:G001", base + 10 * 60_000L), gantry, 1L, 0);
        assertTrue(version.getPoints().get(1).contains("\"g1\""), version.getPoints().toString());
        assertTrue(version.getPoints().get(2).contains("\"g2\""), version.getPoints().toString());
    }

    private LocationInfo location(String key, String code, String type, String lon, String lat) {
        LocationInfo info = new LocationInfo();
        info.setKey(key);
        info.setRawCode(key);
        info.setStandardCode(code);
        info.setType(type);
        info.setRoadCode("G60");
        info.setSectionCode("S001");
        info.setOrgCode("O001");
        info.setPileNo("K100+000");
        info.setLongitude(lon);
        info.setLatitude(lat);
        return info;
    }

    private TrafficEvent event(String uuid, String plate, String stateType, String location, long time) {
        TrafficEvent event = new TrafficEvent();
        event.setPointUuid(uuid);
        event.setPlateRaw(plate);
        event.setPlateKey(plate);
        event.setStateType(stateType);
        event.setCaptureTime(time);
        event.setLocationCode(location);
        event.setPayloadJson("{\"vehicleid\":\"" + plate + "\"}");
        return event;
    }
}

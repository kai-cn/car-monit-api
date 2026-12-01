package com.ruoyi.base.flink.parse;

import com.ruoyi.base.flink.model.TrafficEvent;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TrafficMessageParserTest {

    private static final long NOW = 1_700_000_000_000L;

    @Test
    void parseLegacyEnter() {
        String json = "{\"operationType\":\"INSERT\",\"data\":{\"bigId\":\"E1\",\"entime\":\"2023-11-14 22:00:00\","
                + "\"vehicleid\":\"赣A12345\",\"entollstationid\":\"T001\"}}";
        TrafficEvent event = TrafficMessageParser.parse(json, NOW);
        assertEquals("E1", event.getPointUuid());
        assertEquals("赣A12345", event.getPlateKey());
        assertEquals("FeeStationEnter", event.getStateType());
        assertEquals("station:T001", event.getLocationCode());
        assertTrue(event.getCaptureTime() > 0);
    }

    @Test
    void parseLegacyGantryAndFee() {
        String gantry = "{\"data\":{\"big_id\":\"G1\",\"platenumber\":\"赣A12345\","
                + "\"snapshottime\":\"2023-11-14 22:10:00\",\"deviceip\":\"36.1.1.1\"}}";
        TrafficEvent g = TrafficMessageParser.parse(gantry, NOW);
        assertEquals("GantryCapture", g.getStateType());
        assertEquals("gantryip:36.1.1.1", g.getLocationCode());

        String fee = "{\"data\":{\"big_id\":\"F1\",\"vehicleplate\":\"赣A12345\","
                + "\"transtime\":\"2023-11-14 22:20:00\",\"gantryid\":\"G002\"}}";
        TrafficEvent f = TrafficMessageParser.parse(fee, NOW);
        assertEquals("FeeRecord", f.getStateType());
        assertEquals("gantry:G002", f.getLocationCode());
    }

    @Test
    void parseStandard() {
        String json = "{\"schemaVersion\":1,\"eventId\":\"S1\",\"pointUuid\":\"S1\","
                + "\"stateType\":\"FeeStationExit\",\"sourceSystem\":\"IOTDA\",\"plateRaw\":\"赣A12345\","
                + "\"captureTime\":\"2023-11-14T23:00:00.000+08:00\",\"locationCode\":\"station:T001\","
                + "\"payload\":{\"extollstationid\":\"T001\"}}";
        TrafficEvent event = TrafficMessageParser.parse(json, NOW);
        assertEquals("S1", event.getPointUuid());
        assertEquals("FeeStationExit", event.getStateType());
        assertEquals("赣A12345", event.getPlateKey());
    }

    @Test
    void parseCdc() {
        String json = "{\"payload\":{\"after\":{\"big_id\":\"C1\",\"platenumber\":\"赣A12345\","
                + "\"snapshottime\":\"2023-11-14 22:10:00\",\"deviceip\":\"36.1.1.1\"}}}";
        TrafficEvent event = TrafficMessageParser.parse(json, NOW);
        assertEquals("GantryCapture", event.getStateType());
        assertEquals("C1", event.getPointUuid());
    }

    @Test
    void futureTimeRejected() {
        long future = NOW + 6 * 60 * 1000L;
        String json = "{\"data\":{\"bigId\":\"E2\",\"vehicleid\":\"赣A12345\","
                + "\"entollstationid\":\"T001\",\"entime\":" + future + "}}";
        assertThrows(IllegalArgumentException.class, () -> TrafficMessageParser.parse(json, NOW));
    }

    @Test
    void invalidJsonRejected() {
        assertThrows(IllegalArgumentException.class, () -> TrafficMessageParser.parse("not-json", NOW));
    }

    @Test
    void missingPlateRejected() {
        String json = "{\"data\":{\"bigId\":\"E3\",\"entollstationid\":\"T001\","
                + "\"entime\":\"2023-11-14 22:00:00\"}}";
        assertThrows(IllegalArgumentException.class, () -> TrafficMessageParser.parse(json, NOW));
    }

    @Test
    void unknownStateRejected() {
        String json = "{\"data\":{\"bigId\":\"E4\",\"vehicleid\":\"赣A12345\",\"entime\":\"2023-11-14 22:00:00\"}}";
        assertEquals("FeeStationEnter", TrafficMessageParser.parse(json, NOW).getStateType());
    }
}

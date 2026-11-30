package com.ruoyi.base.flink.parse;

import com.ruoyi.base.flink.mapping.SourceMappingRegistry;
import com.ruoyi.base.flink.model.StandardTrafficEvent;
import com.ruoyi.base.flink.model.TrafficOperation;
import com.ruoyi.base.flink.normalize.TimeNormalizer;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TrafficMessageParserTest {

    private TrafficMessageParser parser;

    @BeforeEach
    void setUp() {
        SourceMappingRegistry registry = SourceMappingRegistry.defaults(false);
        parser = new TrafficMessageParser(registry, false, 300_000L);
    }

    @Test
    void parsesLegacyEnvelope() {
        String raw = "{\"operationType\":\"INSERT\",\"data\":{"
                + "\"big_id\":\"1001\",\"platenumber\":\"赣K05828\","
                + "\"snapshottime\":\"2025-10-01 10:05:49\",\"deviceip\":\"36.103.130.67\","
                + "\"gantrycode\":\"G151736058000810010\",\"gantryname\":\"测试门架\","
                + "\"sectioncode\":\"200R50061360829000\"}}";

        TrafficMessageParser.ParsedMessage parsed = parser.parse(raw, System.currentTimeMillis());

        assertTrue(parsed.isSuccess(), parsed.getErrorReason());
        StandardTrafficEvent event = parsed.getEvent();
        assertEquals("GantryCapture", event.getStateType());
        assertEquals("赣K05828", event.getPlateKey());
        assertEquals("1001", event.getPointUuid());
        assertEquals("gantryip:36.103.130.67", event.getLocationCode());
        assertEquals(TimeNormalizer.parse("2025-10-01 10:05:49"), event.getCaptureTime());
        assertEquals("G151736058000810010", event.attribute("gantrycode"));
        assertEquals("200R50061360829000", event.getSectionCode());
    }

    @Test
    void parsesDebeziumCdcMessage() {
        String raw = "{\"schema\":{},\"payload\":{"
                + "\"before\":null,\"after\":{\"big_id\":\"2002\",\"platenumber\":\"赣A12345\","
                + "\"snapshottime\":\"2025-10-01 11:00:00\",\"deviceip\":\"36.1.1.1\"},"
                + "\"source\":{\"table\":\"ods_rt_szdn_snapshot_flow_addcode\"},\"op\":\"c\"}}";

        TrafficMessageParser.ParsedMessage parsed = parser.parse(raw, System.currentTimeMillis());

        assertTrue(parsed.isSuccess(), parsed.getErrorReason());
        assertEquals("CDC", parsed.getEvent().getSourceSystem());
        assertEquals(TrafficOperation.INSERT, parsed.getEvent().getOperation());
        assertEquals("2002", parsed.getEvent().getSourceKey());
    }

    @Test
    void parsesStandardEvent() {
        String raw = "{\"schemaVersion\":1,\"eventId\":\"IOTDA:GantryCapture:3003\","
                + "\"pointUuid\":\"p-3003\",\"stateType\":\"GantryCapture\","
                + "\"sourceSystem\":\"IOTDA\",\"sourceKey\":\"3003\",\"plateRaw\":\"赣A88888\","
                + "\"captureTime\":\"2025-10-01T12:00:00+08:00\",\"locationCode\":\"gantryip:9.9.9.9\"}";

        TrafficMessageParser.ParsedMessage parsed = parser.parse(raw, System.currentTimeMillis());

        assertTrue(parsed.isSuccess(), parsed.getErrorReason());
        StandardTrafficEvent event = parsed.getEvent();
        assertEquals("IOTDA", event.getSourceSystem());
        assertEquals("p-3003", event.getPointUuid());
        assertEquals("赣A88888", event.getPlateKey());
        assertEquals(TimeNormalizer.parse("2025-10-01T12:00:00+08:00"), event.getCaptureTime());
    }

    @Test
    void missingPlateGoesToError() {
        String raw = "{\"operationType\":\"INSERT\",\"data\":{"
                + "\"big_id\":\"4004\",\"snapshottime\":\"2025-10-01 10:05:49\"}}";
        TrafficMessageParser.ParsedMessage parsed = parser.parse(raw, System.currentTimeMillis());
        assertFalse(parsed.isSuccess());
        assertEquals("MISSING_PLATE", parsed.getErrorCode());
    }

    @Test
    void missingTimeGoesToError() {
        String raw = "{\"operationType\":\"INSERT\",\"data\":{"
                + "\"big_id\":\"5005\",\"platenumber\":\"赣A12345\"}}";
        TrafficMessageParser.ParsedMessage parsed = parser.parse(raw, System.currentTimeMillis());
        assertFalse(parsed.isSuccess());
        assertEquals("INVALID_CAPTURE_TIME", parsed.getErrorCode());
    }

    @Test
    void futureCaptureTimeGoesToError() {
        long future = System.currentTimeMillis() + 3_600_000L;
        java.text.SimpleDateFormat sdf = new java.text.SimpleDateFormat("yyyy-MM-dd HH:mm:ss");
        sdf.setTimeZone(java.util.TimeZone.getTimeZone("Asia/Shanghai"));
        String time = sdf.format(new java.util.Date(future));
        String raw = "{\"operationType\":\"INSERT\",\"data\":{"
                + "\"big_id\":\"6006\",\"platenumber\":\"赣A12345\",\"snapshottime\":\"" + time + "\"}}";
        TrafficMessageParser.ParsedMessage parsed = parser.parse(raw, System.currentTimeMillis());
        assertFalse(parsed.isSuccess());
        assertEquals("FUTURE_CAPTURE_TIME", parsed.getErrorCode());
    }

    @Test
    void exitRowWithoutExVehicleIdIsInferredAsExit() {
        String raw = "{\"operationType\":\"INSERT\",\"data\":{"
                + "\"bigId\":\"7007\",\"envehicleid\":\"赣A12345\","
                + "\"extime\":\"2025-10-01 12:00:00\",\"extollstationid\":\"T001\"}}";
        TrafficMessageParser.ParsedMessage parsed = parser.parse(raw, System.currentTimeMillis());
        assertTrue(parsed.isSuccess(), parsed.getErrorReason());
        assertEquals("FeeStationExit", parsed.getEvent().getStateType());
        assertEquals(Boolean.FALSE, parsed.getEvent().getDirection());
    }

    @Test
    void malformedJsonGoesToError() {
        TrafficMessageParser.ParsedMessage parsed = parser.parse("{not-json", System.currentTimeMillis());
        assertFalse(parsed.isSuccess());
        assertEquals("JSON_PARSE_ERROR", parsed.getErrorCode());
        assertNotNull(parsed.getErrorReason());
    }
}

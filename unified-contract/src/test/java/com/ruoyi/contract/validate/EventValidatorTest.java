package com.ruoyi.contract.validate;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import com.ruoyi.contract.hash.PayloadHasher;
import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;

import org.junit.Test;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 信封校验的规则码逐例断言。
 *
 * <p>每个用例只改一个字段，断言"哪条规则被触发"。这样失败信息能直接告诉人
 * 是哪条规则退化，而不是一句"ok 不对"。
 *
 * <p>负向样本的期望码与 Python 侧完全一致；新增规则必须先改
 * {@code tools/unified-platform/validate_events.py} 的码表，再改这里。
 *
 * @author A-契约
 * @since T-01
 */
public class EventValidatorTest {

    private static final String PLATE = "\u8d63B21E85";

    private static SourceRegistry registry() {
        Map<String, SourceSpec> map = new LinkedHashMap<String, SourceSpec>();
        SourceSpec gantry = new SourceSpec("HUAWEI_IOTDA", "GantryCapture",
                Arrays.asList("big_id"), true,
                Arrays.asList("INSERT", "UPDATE"), "Asia/Shanghai", "platenumber");
        map.put(gantry.key(), gantry);
        return new SourceRegistry(map);
    }

    private static EventValidator validator() {
        return new EventValidator(registry(), true);
    }

    /** 构造一条合法事件；每个用例在它上面改一个字段。 */
    private static Map<String, JsonValue> base() {
        Map<String, JsonValue> event = new LinkedHashMap<String, JsonValue>();
        event.put("schemaVersion", JsonValue.of(1));
        event.put("eventId", JsonValue.of("IOTDA:GantryCapture:SAMPLE-0001"));
        event.put("sourceSystem", JsonValue.of("HUAWEI_IOTDA"));
        event.put("sourceEventType", JsonValue.of("GantryCapture"));
        event.put("sourceKey", JsonValue.of("SAMPLE-0001"));
        event.put("sourceVersion", JsonValue.ofNull());
        event.put("versionQuality", JsonValue.of("SOURCE_VERSION_UNKNOWN"));
        event.put("operation", JsonValue.of("INSERT"));
        event.put("eventTime", JsonValue.of("2026-12-11T10:20:30+08:00"));
        event.put("ingestTime", JsonValue.of("2026-12-11T10:20:31+08:00"));
        event.put("businessDate", JsonValue.of("2026-12-11"));
        event.put("plateGroupKey", JsonValue.of(PLATE));
        Map<String, JsonValue> payload = new LinkedHashMap<String, JsonValue>();
        payload.put("big_id", JsonValue.of("SAMPLE-0001"));
        payload.put("platenumber", JsonValue.of(PLATE));
        payload.put("snapshottime", JsonValue.of("2026-12-11 10:20:30"));
        event.put("payload", JsonValue.object(payload));
        return event;
    }

    private static List<String> codes(Map<String, JsonValue> event, boolean strict) {
        EventValidator validator = new EventValidator(registry(), strict);
        return EventValidator.errorCodes(validator.validate(JsonValue.object(event)));
    }

    private static List<String> codes(Map<String, JsonValue> event) {
        return codes(event, true);
    }

    @Test
    public void goldenEventPassesWithoutWarnings() {
        EventValidator validator = validator();
        List<Issue> issues = validator.validate(JsonValue.object(base()));
        assertEquals("合法样本不应有任何问题: " + issues, 0, issues.size());
    }

    @Test
    public void e001EventIdFormat() {
        Map<String, JsonValue> event = base();
        event.put("eventId", JsonValue.of("no-colons"));
        assertEquals(Arrays.asList("E001"), codes(event));
    }

    @Test
    public void e002PrefixMismatch() {
        Map<String, JsonValue> event = base();
        event.put("eventId", JsonValue.of("GPS_PLATFORM:GantryCapture:SAMPLE-0001"));
        assertEquals(Arrays.asList("E002"), codes(event));
    }

    @Test
    public void e003EventTypeMismatch() {
        Map<String, JsonValue> event = base();
        event.put("eventId", JsonValue.of("IOTDA:StationCapture:SAMPLE-0001"));
        assertEquals(Arrays.asList("E003"), codes(event));
    }

    @Test
    public void e004PayloadMustBeObject() {
        Map<String, JsonValue> event = base();
        event.put("payload", JsonValue.of("not-an-object"));
        assertTrue(codes(event).contains("E004"));
    }

    @Test
    public void e005MissingPrimaryKeyColumn() {
        Map<String, JsonValue> event = base();
        event.put("payload", JsonValue.object(new LinkedHashMap<String, JsonValue>()));
        assertEquals(Arrays.asList("E005"), codes(event));
    }

    @Test
    public void e006SourceKeyMismatch() {
        Map<String, JsonValue> event = base();
        event.put("sourceKey", JsonValue.of("WRONG"));
        assertTrue(codes(event).contains("E006"));
    }

    @Test
    public void e007OperationNotSupported() {
        Map<String, JsonValue> event = base();
        event.put("operation", JsonValue.of("UPSERT"));
        assertTrue(codes(event).contains("E007"));
    }

    @Test
    public void e008DeletePayloadMustBeEmpty() {
        Map<String, JsonValue> event = base();
        event.put("operation", JsonValue.of("DELETE"));
        assertTrue(codes(event).contains("E008"));
    }

    @Test
    public void deleteEmptyPayloadDoesNotRequirePrimaryKey() {
        // DELETE 的业务键在信封 sourceKey 上，payload 必须是空对象；
        // 若仍按 payload 推导主键，会误报 E005 —— Python 侧与 schema 已按此语义修正
        Map<String, SourceSpec> map = new LinkedHashMap<String, SourceSpec>();
        SourceSpec revision = new SourceSpec("TEST", "Revision",
                Arrays.asList("id"), true,
                Arrays.asList("INSERT", "DELETE"), "Asia/Shanghai", null);
        map.put(revision.key(), revision);
        EventValidator validator = new EventValidator(new SourceRegistry(map), true);

        Map<String, JsonValue> event = base();
        event.put("eventId", JsonValue.of("TEST:Revision:1"));
        event.put("sourceSystem", JsonValue.of("TEST"));
        event.put("sourceEventType", JsonValue.of("Revision"));
        event.put("sourceKey", JsonValue.of("1"));
        event.put("operation", JsonValue.of("DELETE"));
        event.put("payload", JsonValue.object(new LinkedHashMap<String, JsonValue>()));
        event.put("plateGroupKey", JsonValue.ofNull());

        List<String> errorCodes = EventValidator.errorCodes(
                validator.validate(JsonValue.object(event)));
        assertFalse("DELETE 空 payload 不应报 E005: " + errorCodes,
                errorCodes.contains("E005"));
        assertFalse("DELETE 空 payload 不应报 E008: " + errorCodes,
                errorCodes.contains("E008"));
    }

    @Test
    public void v001MissingVersionNeedsUnknownQuality() {
        Map<String, JsonValue> event = base();
        event.put("versionQuality", JsonValue.of("ORDERED"));
        assertEquals(Arrays.asList("V001"), codes(event));
    }

    @Test
    public void v002PresentVersionNeedsOrderedQuality() {
        Map<String, JsonValue> event = base();
        event.put("sourceVersion", JsonValue.of("v1"));
        event.put("versionQuality", JsonValue.of("SOURCE_VERSION_UNKNOWN"));
        assertEquals(Arrays.asList("V002"), codes(event));
    }

    @Test
    public void t001UnknownTimezone() {
        Map<String, JsonValue> event = base();
        event.put("sourceTimeZone", JsonValue.of("Mars/Olympus"));
        assertEquals(Arrays.asList("T001"), codes(event));
    }

    @Test
    public void t002UnparseableEventTime() {
        Map<String, JsonValue> event = base();
        event.put("eventTime", JsonValue.of("not-a-time"));
        assertEquals(Arrays.asList("T002"), codes(event));
    }

    @Test
    public void t003UnparseableIngestTime() {
        Map<String, JsonValue> event = base();
        event.put("ingestTime", JsonValue.of("2026-12-11"));
        assertEquals(Arrays.asList("T003"), codes(event));
    }

    @Test
    public void t004ClockSkewExceeded() {
        Map<String, JsonValue> event = base();
        event.put("eventTime", JsonValue.of("2026-12-11T10:30:00+08:00"));
        event.put("ingestTime", JsonValue.of("2026-12-11T10:20:00+08:00"));
        event.put("businessDate", JsonValue.of("2026-12-11"));
        assertEquals(Arrays.asList("T004"), codes(event));
    }

    @Test
    public void t006BusinessDateMismatch() {
        Map<String, JsonValue> event = base();
        event.put("businessDate", JsonValue.of("2020-01-01"));
        assertEquals(Arrays.asList("T006"), codes(event));
    }

    @Test
    public void h002HashMismatch() {
        Map<String, JsonValue> event = base();
        event.put("payloadHash", JsonValue.of("sha256:deadbeef"));
        assertEquals(Arrays.asList("H002"), codes(event));
    }

    @Test
    public void h003LenientModeDowngradesToWarning() {
        Map<String, JsonValue> event = base();
        event.put("payloadHash", JsonValue.of("sha256:deadbeef"));
        EventValidator validator = new EventValidator(registry(), false);
        List<Issue> issues = validator.validate(JsonValue.object(event));
        assertTrue("宽松模式不应拒收", EventValidator.passed(issues));
        assertTrue(EventValidator.warnCodes(issues).contains("H003"));
    }

    @Test
    public void p001MissingPlateGroupKeyWarnsOnly() {
        Map<String, JsonValue> event = base();
        event.remove("plateGroupKey");
        EventValidator validator = validator();
        List<Issue> issues = validator.validate(JsonValue.object(event));
        assertTrue("缺 plateGroupKey 只是告警", EventValidator.passed(issues));
        assertTrue(EventValidator.warnCodes(issues).contains("P001"));
    }

    @Test
    public void p002PlateMismatchWarnsOnly() {
        Map<String, JsonValue> event = base();
        event.put("plateGroupKey", JsonValue.of("\u8d63B00000"));
        EventValidator validator = validator();
        List<Issue> issues = validator.validate(JsonValue.object(event));
        assertTrue(EventValidator.passed(issues));
        assertTrue(EventValidator.warnCodes(issues).contains("P002"));
    }

    @Test
    public void validHashIsAccepted() {
        Map<String, JsonValue> event = base();
        JsonValue withHash = JsonValue.object(event);
        event.put("payloadHash", JsonValue.of(PayloadHasher.payloadHash(withHash)));
        assertFalse("合法哈希不应报错", codes(event).contains("H002"));
    }

    @Test
    public void compositeKeySourceJoinsSortedColumns() {
        // 复合主键按列名排序后拼 c=v|，与 Python expected_source_key 一致
        Map<String, SourceSpec> map = new LinkedHashMap<String, SourceSpec>();
        SourceSpec gps = new SourceSpec("GPS_PLATFORM", "VehicleLocation",
                Arrays.asList("reportTime", "deviceId"), false,
                Arrays.asList("INSERT"), "Asia/Shanghai", "plate");
        map.put(gps.key(), gps);
        SourceRegistry registry = new SourceRegistry(map);

        Map<String, JsonValue> payload = new LinkedHashMap<String, JsonValue>();
        payload.put("deviceId", JsonValue.of("D1"));
        payload.put("reportTime", JsonValue.of("2026-12-11 10:00:00"));
        Map<String, JsonValue> event = new LinkedHashMap<String, JsonValue>();
        event.put("sourceSystem", JsonValue.of("GPS_PLATFORM"));
        event.put("sourceEventType", JsonValue.of("VehicleLocation"));
        event.put("sourceKey", JsonValue.of("deviceId=D1|reportTime=2026-12-11 10:00:00"));
        event.put("operation", JsonValue.of("INSERT"));
        event.put("eventTime", JsonValue.of("2026-12-11T10:00:00+08:00"));
        event.put("ingestTime", JsonValue.of("2026-12-11T10:00:01+08:00"));
        event.put("payload", JsonValue.object(payload));

        List<Issue> issues = new EventValidator(registry, true).validate(JsonValue.object(event));
        List<String> errorCodes = new ArrayList<String>();
        for (Issue issue : issues) {
            if (issue.isError()) {
                errorCodes.add(issue.code());
            }
        }
        assertFalse("复合主键推导不应报 E006: " + issues, errorCodes.contains("E006"));
    }

    @Test
    public void unregisteredSourceIsS003() {
        Map<String, JsonValue> event = base();
        event.put("sourceSystem", JsonValue.of("GHOST"));
        event.put("sourceEventType", JsonValue.of("Nope"));
        assertEquals(Arrays.asList("S003"), codes(event));
    }

    @Test
    public void jsonParserRoundTripKeepsValidatorResult() {
        // CLI 走的是"文本 → 解析 → 校验"，单测走"直接构造"，两条路径必须同结论
        String text = "{\"schemaVersion\":1,\"eventId\":\"IOTDA:GantryCapture:SAMPLE-0001\","
                + "\"sourceSystem\":\"HUAWEI_IOTDA\",\"sourceEventType\":\"GantryCapture\","
                + "\"sourceKey\":\"SAMPLE-0001\",\"sourceVersion\":null,"
                + "\"versionQuality\":\"SOURCE_VERSION_UNKNOWN\",\"operation\":\"INSERT\","
                + "\"eventTime\":\"2026-12-11T10:20:30+08:00\","
                + "\"ingestTime\":\"2026-12-11T10:20:31+08:00\","
                + "\"businessDate\":\"2026-12-11\",\"plateGroupKey\":\"" + PLATE + "\","
                + "\"payload\":{\"big_id\":\"SAMPLE-0001\",\"platenumber\":\"" + PLATE + "\"}}";
        List<Issue> issues = validator().validate(JsonParser.parse(text));
        assertTrue("文本路径应通过: " + issues, EventValidator.passed(issues));
    }
}

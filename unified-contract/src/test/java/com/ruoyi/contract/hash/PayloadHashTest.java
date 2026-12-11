package com.ruoyi.contract.hash;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.fail;

import com.ruoyi.contract.jcs.JcsException;
import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;

import org.junit.Test;

/**
 * payloadHash 的黄金样本与字段纪律。
 *
 * <p>期望值由权威实现 {@code tools/unified-platform/jcs.py} 对同一份 golden 样本算出：
 * {@code sha256:8b7e49d4...}。这个常量是跨语言契约的锚点——Java 侧算出别的值，
 * 说明 JCS 或字段集合已经漂移，不需要等对账报错才发现。
 *
 * @author A-契约
 * @since T-01
 */
public class PayloadHashTest {

    /** 与 contracts/unified-platform/examples/HUAWEI_IOTDA.GantryCapture.json 对应。 */
    private static final String GOLDEN = "{"
            + "\"schemaVersion\":1,"
            + "\"eventId\":\"IOTDA:GantryCapture:SAMPLE-0001\","
            + "\"pointUuid\":\"SAMPLE-0001\","
            + "\"sourceSystem\":\"HUAWEI_IOTDA\","
            + "\"sourceEventType\":\"GantryCapture\","
            + "\"sourceKey\":\"SAMPLE-0001\","
            + "\"sourceVersion\":null,"
            + "\"versionQuality\":\"SOURCE_VERSION_UNKNOWN\","
            + "\"operation\":\"INSERT\","
            + "\"eventTime\":\"2026-12-11T10:20:30+08:00\","
            + "\"ingestTime\":\"2026-12-11T10:20:31+08:00\","
            + "\"businessDate\":\"2026-12-11\","
            + "\"payload\":{"
            + "\"big_id\":\"SAMPLE-0001\","
            + "\"platenumber\":\"\u8d63B21E85\","
            + "\"cardirectioncode\":\"0\","
            + "\"maindirection\":\"0\","
            + "\"snapshottime\":\"2026-12-11 10:20:30\""
            + "},"
            + "\"payloadHash\":\"sha256:8b7e49d4f1ebb331660089cfc87009cee4df0b94c2cbe249e6b9411c4f436190\""
            + "}";

    @Test
    public void goldenSampleHashMatchesPython() {
        JsonValue event = JsonParser.parse(GOLDEN);
        assertEquals("sha256:8b7e49d4f1ebb331660089cfc87009cee4df0b94c2cbe249e6b9411c4f436190",
                PayloadHasher.payloadHash(event));
    }

    @Test
    public void hashIsStableAcrossKeyOrderAndWhitespace() {
        JsonValue compact = JsonParser.parse(GOLDEN);
        JsonValue reordered = JsonParser.parse("{ \"payloadHash\" : \"sha256:8b7e49d4f1ebb331660089cfc87009cee4df0b94c2cbe249e6b9411c4f436190\","
                + "\"payload\":{\"snapshottime\":\"2026-12-11 10:20:30\",\"maindirection\":\"0\","
                + "\"cardirectioncode\":\"0\",\"platenumber\":\"\u8d63B21E85\",\"big_id\":\"SAMPLE-0001\"},"
                + "\"businessDate\":\"2026-12-11\",\"ingestTime\":\"2026-12-11T10:20:31+08:00\","
                + "\"eventTime\":\"2026-12-11T10:20:30+08:00\",\"operation\":\"INSERT\","
                + "\"versionQuality\":\"SOURCE_VERSION_UNKNOWN\",\"sourceVersion\":null,"
                + "\"sourceKey\":\"SAMPLE-0001\",\"sourceEventType\":\"GantryCapture\","
                + "\"sourceSystem\":\"HUAWEI_IOTDA\",\"pointUuid\":\"SAMPLE-0001\",\"schemaVersion\":1,"
                + "\"eventId\":\"IOTDA:GantryCapture:SAMPLE-0001\"}");
        assertEquals(PayloadHasher.payloadHash(compact), PayloadHasher.payloadHash(reordered));
    }

    @Test
    public void missingHashFieldIsRejected() {
        JsonValue event = JsonParser.parse("{\"sourceSystem\":\"A\",\"sourceEventType\":\"B\","
                + "\"sourceKey\":\"k\",\"operation\":\"INSERT\"}");
        try {
            PayloadHasher.payloadHash(event);
            fail("缺少 payload 必须失败，不能算出另一个哈希");
        } catch (JcsException expected) {
            assertTrue(expected.getMessage().contains("payload"));
        }
    }

    @Test
    public void deleteWithEmptyPayloadStillDependsOnBusinessKey() {
        JsonValue first = JsonParser.parse("{\"sourceSystem\":\"A\",\"sourceEventType\":\"B\","
                + "\"sourceKey\":\"k1\",\"operation\":\"DELETE\",\"payload\":{}}");
        JsonValue second = JsonParser.parse("{\"sourceSystem\":\"A\",\"sourceEventType\":\"B\","
                + "\"sourceKey\":\"k2\",\"operation\":\"DELETE\",\"payload\":{}}");
        assertTrue("不同业务键的 DELETE 不能算出同一个哈希",
                !PayloadHasher.payloadHash(first).equals(PayloadHasher.payloadHash(second)));
    }

    @Test
    public void numberFormattingChangesHash() {
        JsonValue one = JsonParser.parse("{\"sourceSystem\":\"A\",\"sourceEventType\":\"B\","
                + "\"sourceKey\":\"k\",\"operation\":\"INSERT\",\"payload\":{\"v\":1}}");
        JsonValue two = JsonParser.parse("{\"sourceSystem\":\"A\",\"sourceEventType\":\"B\","
                + "\"sourceKey\":\"k\",\"operation\":\"INSERT\",\"payload\":{\"v\":1.0}}");
        assertEquals("1 与 1.0 在 JCS 下必须同值", PayloadHasher.payloadHash(one), PayloadHasher.payloadHash(two));
    }
}

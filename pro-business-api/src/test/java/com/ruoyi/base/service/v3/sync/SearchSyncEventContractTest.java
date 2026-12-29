package com.ruoyi.base.service.v3.sync;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;

import java.util.Collections;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * 契约一致性用例：Outbox 中继产出的事件 JSON 必须满足 Flink {@code ChangeEvent} v2 校验
 * （schemaVersion=2 / operation ∈ INSERT,UPDATE,DELETE / primaryKey / sourceSeq>0 / eventTimeMillis>0），
 * 否则 Flink SearchSyncJob 会把整批事件判 invalid_event 进 DLQ（P1-7 实测问题）。
 */
class SearchSyncEventContractTest {

    private final ObjectMapper mapper = new ObjectMapper();

    private SearchSyncEvent sample(String op) {
        SearchSyncEvent e = new SearchSyncEvent();
        e.setEventId("11111111-1111-1111-1111-111111111111");
        e.setSource("outbox");
        e.setTable("trail");
        e.setOperation(op);
        e.setPrimaryKey("c0ffee00-0000-7000-8000-000000000001");
        e.setEventTimeMillis(1798400000000L);
        e.setSourceSeq(42L);
        e.setCommitTime("2026-12-29T00:00:00Z");
        e.setPayload(Collections.singletonMap("plate_norm", "赣Z9DR01"));
        return e;
    }

    @Test
    void serializedEventMatchesFlinkChangeEventV2() throws Exception {
        String json = mapper.writeValueAsString(sample("I"));
        JsonNode node = mapper.readTree(json);

        assertEquals(2, node.get("schemaVersion").asInt(), "schemaVersion 必须为 2");
        assertEquals("INSERT", node.get("operation").asText(), "op=I 必须归一为 INSERT");
        assertEquals("c0ffee00-0000-7000-8000-000000000001", node.get("primaryKey").asText());
        assertEquals(42L, node.get("sourceSeq").asLong(), "sourceSeq 必须是 outbox 自增 id");
        assertEquals(1798400000000L, node.get("eventTimeMillis").asLong());
        assertEquals("trail", node.get("table").asText());
        assertEquals("outbox", node.get("source").asText());

        // 旧 v1 字段名不得出现在报文里，避免 Flink 侧把 eventTime 当 ISO 字符串解析
        assertFalse(node.has("pk"), "不应再输出 v1 的 pk 字段");
        assertFalse(node.has("op"), "不应再输出 v1 的 op 字段");
        assertFalse(node.has("eventTime"), "不应再输出 v1 的 eventTime 字段");
    }

    @Test
    void operationMappingCoversOutboxCodes() {
        assertEquals("INSERT", mapper.valueToTree(sample("I")).get("operation").asText());
        assertEquals("UPDATE", mapper.valueToTree(sample("U")).get("operation").asText());
        assertEquals("DELETE", mapper.valueToTree(sample("D")).get("operation").asText());
        assertEquals("INSERT", mapper.valueToTree(sample("INSERT")).get("operation").asText());
        assertEquals("UPDATE", mapper.valueToTree(sample("update")).get("operation").asText());
        assertEquals("DELETE", mapper.valueToTree(sample("delete")).get("operation").asText());
    }

    @Test
    void legacyAccessorsStillWorkForApiConsumer() {
        SearchSyncEvent delete = sample("D");
        assertEquals("D", delete.getOp());
        assertEquals(delete.getPrimaryKey(), delete.getPk());
        assertEquals(Long.valueOf(1798400000000L), delete.getEventTime());
        assertTrue("U".equalsIgnoreCase(sample("U").getOp()));
    }

    @Test
    void legacyV1PayloadStillDeserializes() throws Exception {
        String v1 = "{\"eventId\":\"e1\",\"table\":\"trail\",\"pk\":\"abc\",\"op\":\"D\","
                + "\"eventTime\":1798400000000,\"schemaVersion\":1}";
        SearchSyncEvent e = mapper.readValue(v1, SearchSyncEvent.class);
        // v1 报文无 operation/primaryKey，靠 setter 别名兜底，API 侧仍能删文档
        assertEquals("DELETE", e.getOperation());
        assertEquals("abc", e.getPrimaryKey());
        assertEquals(1798400000000L, e.getEventTimeMillis());
    }
}

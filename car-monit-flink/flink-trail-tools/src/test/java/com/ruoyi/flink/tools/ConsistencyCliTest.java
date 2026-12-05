/*
 * @description 对账工具的纯函数单测：字段比对规则、时间解析、ES 范围过滤。
 *              这三处是「报假差异」和「报错时间窗」的高发点，必须有回归网。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.tools;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.Arrays;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class ConsistencyCliTest {

    @Test
    void numberAndStringAreNotEqual() {
        // Spec §8.3：颜色码 keyword 比较，"0" 与 0 视为不等——类型错误必须报出来
        assertNotNull(ConsistencyCli.compareValue("platecolorcode", 0, "0"));
        assertNull(ConsistencyCli.compareValue("platecolorcode", 0, 0));
    }

    @Test
    void moneyUsesTolerance() {
        assertNull(ConsistencyCli.compareValue("fee", 12.345, 12.349));
        assertNotNull(ConsistencyCli.compareValue("fee", 12.345, 12.36));
        // 非金额字段不容差：1.0 vs 1.004 的差在金额容差内，若把容差误用到所有数值字段就会漏报
        assertNotNull(ConsistencyCli.compareValue("laneid", 1.0, 1.004));
    }

    @Test
    void nullAndMissingAreEquivalent() {
        assertNull(ConsistencyCli.compareValue("orgname", null, null));
        assertNotNull(ConsistencyCli.compareValue("orgname", null, "吉安"));
    }

    @Test
    void stringIsTrimmed() {
        assertNull(ConsistencyCli.compareValue("platenumber", " 赣A12345 ", "赣A12345"));
    }

    @Test
    void arrayIsOrderSensitive() {
        assertNull(ConsistencyCli.compareValue("route_gantries", Arrays.asList("a", "b"), Arrays.asList("a", "b")));
        assertNotNull(ConsistencyCli.compareValue("route_gantries", Arrays.asList("a", "b"), Arrays.asList("b", "a")));
        assertNotNull(ConsistencyCli.compareValue("route_gantries", Arrays.asList("a"), Arrays.asList("a", "b")));
    }

    @Test
    void parseInstantSupportsThreeFormats() {
        Instant date = ConsistencyCli.parseInstant("2026-12-05", Instant.EPOCH);
        assertEquals(Instant.parse("2026-12-04T16:00:00Z"), date);   // 上海 00:00
        Instant datetime = ConsistencyCli.parseInstant("2026-12-05 12:00:00", Instant.EPOCH);
        assertEquals(Instant.parse("2026-12-05T04:00:00Z"), datetime);
        // T 分隔（前端常这么传）
        assertEquals(Instant.parse("2026-12-05T04:00:00Z"),
                ConsistencyCli.parseInstant("2026-12-05T12:00:00", Instant.EPOCH));
        Instant millis = ConsistencyCli.parseInstant("1796400000000", Instant.EPOCH);
        assertEquals(1796400000000L, millis.toEpochMilli());
        assertEquals(Instant.EPOCH, ConsistencyCli.parseInstant(null, Instant.EPOCH));
    }

    @Test
    void rangeFilterIsHalfOpenWithEpochMillis() {
        String filter = ConsistencyCli.rangeFilter("extime", Instant.ofEpochMilli(1000), Instant.ofEpochMilli(2000));
        assertTrue(filter.contains("\"gte\":1000"));
        assertTrue(filter.contains("\"lt\":2000"));
        // 必须是 epoch_millis：不显式指定格式时 ES 会按日期字符串解析数字，落到 1970 年
        assertTrue(filter.contains("epoch_millis"));
    }

    @Test
    void idsQueryBodyCarriesAllIdsAndSize() {
        // size 必须等于 id 数：默认 size=10 时，一批 5000 个 id 只有 10 条能命中，
        // 其余 4990 条会被误判成「ES 缺失」——这正是 v0.3 实测踩到的全量误报。
        ObjectNode body = ConsistencyCli.idsQueryBody(Arrays.asList("snapshot:1", "snapshot:2"), false);
        assertEquals(2, body.path("size").asInt());
        assertEquals(false, body.path("_source").asBoolean(true));
        assertEquals(false, body.path("track_total_hits").asBoolean(true));
        JsonNode values = body.path("query").path("ids").path("values");
        assertEquals(2, values.size());
        assertEquals("snapshot:1", values.get(0).asText());
        assertEquals("snapshot:2", values.get(1).asText());
    }

    @Test
    void idsQueryBodyKeepsSourceWhenComparingFields() {
        ObjectNode body = ConsistencyCli.idsQueryBody(Arrays.asList("snapshot:1"), true);
        assertEquals(true, body.path("_source").asBoolean(false));
    }

    @Test
    void collectMissingReturnsDbKeysNotDocIds() {
        // repair 拿返回值回写 DB，必须是主键本身，不能是带表名前缀的 ES _id
        java.util.List<String> keys = Arrays.asList("11", "22", "33");
        java.util.List<String> docIds = Arrays.asList("snapshot:11", "snapshot:22", "snapshot:33");
        java.util.List<String> missing = ConsistencyCli.collectMissing(keys, docIds,
                new java.util.LinkedHashSet<String>(Arrays.asList("snapshot:22")));
        assertEquals(Arrays.asList("11", "33"), missing);
    }
}

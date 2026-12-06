/*
 * @description es-derive 的核心变换：给 _source 补派生字段但不改其它内容。
 *              版本号处理（原版本 + external_gte）由 ES 写入路径保证，这里只钉住
 *              「补字段不能顺手动别的字段」——迁移工具最怕把 route_* 之类的
 *              CDC 独有字段弄丢，那会让「按路段查轨迹」在迁移后集体失效。
 * @author deepseek-v4.1-flash
 * @date 2026-12-06
 */
package com.ruoyi.flink.tools;

import org.junit.jupiter.api.Test;

import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertSame;

class EsDeriveFieldCliTest {

    @Test
    void withFieldMustKeepExistingFields() {
        Map<String, Object> source = new LinkedHashMap<String, Object>();
        source.put("cid", "C-1");
        source.put("entollstationname", "南昌北");
        source.put("route_gantries", Arrays.asList("G1", "G2"));

        Map<String, Object> merged = EsDeriveFieldCli.withField(source, "route_tolls",
                Arrays.asList("南昌北", "南昌东"));

        assertEquals("C-1", merged.get("cid"));
        assertEquals(Arrays.asList("G1", "G2"), merged.get("route_gantries"));
        assertEquals(Arrays.asList("南昌北", "南昌东"), merged.get("route_tolls"));
        // 入参不能被改：调用方还要用它做「已存在字段」判断与日志
        assertFalse(source.containsKey("route_tolls"));
    }

    @Test
    void withFieldMustNotAliasSource() {
        Map<String, Object> source = new LinkedHashMap<String, Object>();
        source.put("cid", "C-1");
        Map<String, Object> merged = EsDeriveFieldCli.withField(source, "route_tolls",
                Arrays.asList("A"));
        assertSame(source.get("cid"), merged.get("cid"));
        merged.put("cid", "C-2");
        assertEquals("C-1", source.get("cid"));
    }

    /** P2-2：历史脏数据里的空数组/null/空串不算「已派生」，必须重算。 */
    @Test
    void emptyOrNullFieldMustCountAsNotDerived() {
        org.junit.jupiter.api.Assertions.assertFalse(EsDeriveFieldCli.alreadyDerived(null));
        org.junit.jupiter.api.Assertions.assertFalse(EsDeriveFieldCli.alreadyDerived(""));
        org.junit.jupiter.api.Assertions.assertFalse(EsDeriveFieldCli.alreadyDerived("   "));
        org.junit.jupiter.api.Assertions.assertFalse(EsDeriveFieldCli.alreadyDerived(Arrays.asList()));
        org.junit.jupiter.api.Assertions.assertFalse(EsDeriveFieldCli.alreadyDerived(new LinkedHashMap<String, Object>()));
        // 有内容的才算派生过
        org.junit.jupiter.api.Assertions.assertTrue(EsDeriveFieldCli.alreadyDerived(Arrays.asList("站A")));
        org.junit.jupiter.api.Assertions.assertTrue(EsDeriveFieldCli.alreadyDerived("站A"));
    }

    /** 断点续跑：默认只扫「没有该字段」的文档，进程崩了重跑即续传。 */
    @Test
    void onlyMissingScrollBodyMustFilterByExists() {
        String body = EsDeriveFieldCli.scrollBody(500, null, "route_tolls", true);
        org.junit.jupiter.api.Assertions.assertTrue(body.contains("\"must_not\""));
        org.junit.jupiter.api.Assertions.assertTrue(body.contains("\"exists\":{\"field\":\"route_tolls\"}"));
        // 必须带 version：写回要用原版本 external_gte，缺了会退化成内部版本自增
        org.junit.jupiter.api.Assertions.assertTrue(body.contains("\"version\":true"));
        org.junit.jupiter.api.Assertions.assertFalse(body.contains("match_all"));
    }

    @Test
    void fullScanScrollBodyMustUseMatchAllAndKeepSlice() {
        String body = EsDeriveFieldCli.scrollBody(1000, "2/4", "route_tolls", false);
        org.junit.jupiter.api.Assertions.assertTrue(body.contains("\"match_all\":{}"));
        org.junit.jupiter.api.Assertions.assertFalse(body.contains("must_not"));
        org.junit.jupiter.api.Assertions.assertTrue(body.contains("\"slice\":{\"id\":2,\"max\":4}"));
    }

    /** DLQ 必须是可解析的 NDJSON，且同一文档多次失败只回放一次。 */
    @Test
    void dlqMustBeNdjsonAndDedupedOnRead() throws Exception {
        java.nio.file.Path file = java.nio.file.Files.createTempFile("derive-dlq", ".ndjson");
        try {
            EsDeriveFieldCli.appendDlq(file.toString(), "idx-1", "trail:1", 2, 403, "blocked");
            EsDeriveFieldCli.appendDlq(file.toString(), "idx-1", "trail:1", 2, 403, "blocked again");
            EsDeriveFieldCli.appendDlq(file.toString(), "idx-1", "trail:2", 5, 400, "bad mapping");

            java.util.List<String> lines = java.nio.file.Files.readAllLines(file);
            assertEquals(3, lines.size());
            com.fasterxml.jackson.databind.JsonNode first =
                    com.ruoyi.flink.common.util.Json.readTree(lines.get(0));
            assertEquals("idx-1", first.path("index").asText());
            assertEquals("trail:1", first.path("id").asText());
            assertEquals(403, first.path("status").asInt());

            java.util.List<EsDeriveFieldCli.DlqEntry> entries = EsDeriveFieldCli.readDlq(file.toString());
            assertEquals(2, entries.size(), "同一 index+id 只能回放一次");
        } finally {
            java.nio.file.Files.deleteIfExists(file);
        }
    }
}

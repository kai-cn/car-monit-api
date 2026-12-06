/*
 * @description _cat/indices 响应解析测试。EsHttpClient 带 Accept: application/json，
 *              _cat 会返回 JSON 数组；按行解析会把整段 JSON 当成一个索引名，
 *              PUT /[{...}]/_mapping 直接 400（实测：Cross-cluster calls are not supported）。
 *              这个用例钉住两种形态都能解析出真实索引名。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.tools;

import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

class EsAdminCliTest {

    @Test
    void jsonFormatMustYieldIndexNames() {
        String body = "[{\"index\":\"trail-fitting-v2-202611\"},{\"index\":\"trail-fitting-v2-202610\"}]";
        List<String> indices = EsAdminCli.parseCatIndices(body);
        assertEquals(2, indices.size());
        assertEquals("trail-fitting-v2-202611", indices.get(0));
        assertEquals("trail-fitting-v2-202610", indices.get(1));
    }

    @Test
    void plainTextFormatMustAlsoWork() {
        String body = "trail-fitting-v2-202611\ntrail-fitting-v2-202610\n";
        List<String> indices = EsAdminCli.parseCatIndices(body);
        assertEquals(2, indices.size());
        assertEquals("trail-fitting-v2-202610", indices.get(1));
    }

    @Test
    void emptyResponseMustYieldEmptyList() {
        assertTrue(EsAdminCli.parseCatIndices("").isEmpty());
        assertTrue(EsAdminCli.parseCatIndices("[]").isEmpty());
        assertTrue(EsAdminCli.parseCatIndices("  \n ").isEmpty());
    }
}

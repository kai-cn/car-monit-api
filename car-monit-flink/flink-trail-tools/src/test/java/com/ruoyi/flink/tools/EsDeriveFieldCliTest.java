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
}

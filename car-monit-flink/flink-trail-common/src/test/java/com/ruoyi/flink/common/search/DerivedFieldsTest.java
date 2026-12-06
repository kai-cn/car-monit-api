/*
 * @description 派生字段注册表测试：规则必须可被三条写入路径共用，且字段必须在 ES 模板里定义。
 *              ES 模板是 dynamic=strict，派生字段若只写进文档、没进模板，整条文档会 400 进 DLQ；
 *              这类错误在单元测试里拦住，比上线后看 DLQ 便宜得多。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.search;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.util.Json;
import org.junit.jupiter.api.Test;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

class DerivedFieldsTest {

    /** 逻辑表 → 模板文件（新增注册表项时同步补这里，否则测试会漏检）。 */
    private static final Map<String, String> TEMPLATE_FILES = new LinkedHashMap<String, String>();

    static {
        TEMPLATE_FILES.put("trail", "v2-trail-fitting.json");
    }

    @Test
    void trailRegistersRouteTolls() {
        assertThat(DerivedFields.fieldNames("trail")).containsExactly("route_tolls");
        assertThat(DerivedFields.find("trail", "route_tolls")).isNotNull();
        assertThat(DerivedFields.find("trail", "route_gantries")).isNull();
        assertThat(DerivedFields.find("snapshot", "route_tolls")).isNull();
        assertThat(DerivedFields.derivers("not-a-table")).isEmpty();
    }

    @Test
    void applyWritesDerivedArrayAndSkipsNull() {
        Map<String, Object> row = new LinkedHashMap<String, Object>();
        row.put("entollstationname", "南昌北");
        row.put("extollstationname", "景德镇北");
        Map<String, Object> doc = new LinkedHashMap<String, Object>();
        DerivedFields.apply("trail", row, doc);
        assertThat(doc).containsEntry("route_tolls", Arrays.asList("南昌北", "景德镇北"));

        // 两列都空（null/空串/空白）：不写字段，避免「无数据」被当成「已派生」
        Map<String, Object> emptyRow = new LinkedHashMap<String, Object>();
        emptyRow.put("entollstationname", "  ");
        emptyRow.put("extollstationname", "");
        Map<String, Object> emptyDoc = new LinkedHashMap<String, Object>();
        DerivedFields.apply("trail", emptyRow, emptyDoc);
        assertThat(emptyDoc).doesNotContainKey("route_tolls");
    }

    @Test
    void tollNamesDedupeTrimAndOrder() {
        Map<String, Object> same = new LinkedHashMap<String, Object>();
        same.put("entollstationname", " 南昌北 ");
        same.put("extollstationname", "南昌北");
        assertThat(DerivedFields.tollNames(same)).containsExactly("南昌北");

        Map<String, Object> onlyExit = new LinkedHashMap<String, Object>();
        onlyExit.put("extollstationname", "景德镇北");
        assertThat(DerivedFields.tollNames(onlyExit)).containsExactly("景德镇北");

        assertThat(DerivedFields.tollNames(null)).isNull();
    }

    /** 注册的每个派生字段都必须在对应模板里定义，否则 strict 模板会 400。 */
    @Test
    void everyRegisteredFieldMustExistInTemplate() throws Exception {
        for (Map.Entry<String, String> e : TEMPLATE_FILES.entrySet()) {
            JsonNode props = templateProperties(e.getValue());
            for (String field : DerivedFields.fieldNames(e.getKey())) {
                assertThat(props.has(field))
                        .as("模板 %s 缺少派生字段 %s（strict 模板会 400）", e.getValue(), field)
                        .isTrue();
            }
        }
    }

    private static JsonNode templateProperties(String fileName) throws Exception {
        Path path = Paths.get("..", "deploy", "es", fileName);
        if (!Files.isRegularFile(path)) {
            // 从模块目录跑测试时路径不同，按仓库根再试一次
            path = Paths.get("deploy", "es", fileName);
        }
        JsonNode root = Json.readTree(new String(Files.readAllBytes(path), StandardCharsets.UTF_8));
        return root.path("template").path("mappings").path("properties");
    }
}

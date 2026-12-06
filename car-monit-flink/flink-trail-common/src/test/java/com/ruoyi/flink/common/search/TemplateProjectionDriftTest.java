/*
 * @description 模板/投影漂移测试。ES 模板是 dynamic=strict：投影里多一个模板没定义的字段，
 *              整条文档就是 400，事件全进 DLQ。这里对 9 张表各造一行「覆盖所有映射列」的数据，
 *              把投影结果的字段逐个对照 deploy/es 模板，缺一个就失败。
 *              该用例的价值：新增列/改字段名时先在这里红，而不是上线后 DLQ 爆量。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.search;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.util.Json;
import org.junit.jupiter.api.Test;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

class TemplateProjectionDriftTest {

    private static final Map<String, String> TEMPLATE_FILES = new LinkedHashMap<String, String>();

    static {
        TEMPLATE_FILES.put("snapshot-flow-v2", "v2-snapshot-flow.json");
        TEMPLATE_FILES.put("fee-records-v2", "v2-fee-records.json");
        TEMPLATE_FILES.put("trail-fitting-v2", "v2-trail-fitting.json");
    }

    @Test
    void everyProjectedFieldMustExistInTemplate() throws Exception {
        for (TableSpec spec : SearchTables.all()) {
            Map<String, Object> doc = SearchDocumentMapper.toDocument(spec, syntheticRow(spec));
            assertThat(doc).as("表 %s 投影失败", spec.logicalName()).isNotNull();

            JsonNode properties = templateProperties(spec.indexPrefix());
            List<String> missing = new ArrayList<String>();
            for (String field : doc.keySet()) {
                if (!properties.has(field)) {
                    missing.add(field);
                }
            }
            assertThat(missing)
                    .as("表 %s 的投影字段未在模板 %s 中定义（strict 下会 400 进 DLQ）",
                            spec.logicalName(), TEMPLATE_FILES.get(spec.indexPrefix()))
                    .isEmpty();

            if ("weight".equals(spec.logicalName())) {
                // 实测 vehicleTypeCode 全为非数值（X9/X30/...），必须走 keyword，不能塞 short cartypecode
                assertThat(doc).containsKey("vehicletypecode");
                assertThat(doc).doesNotContainKey("cartypecode");
            }
        }
    }

    private static JsonNode templateProperties(String indexPrefix) throws Exception {
        String file = TEMPLATE_FILES.get(indexPrefix);
        assertThat(file).as("索引前缀 %s 没有对应模板", indexPrefix).isNotNull();
        Path path = Paths.get("..", "deploy", "es", file);
        assertThat(Files.exists(path)).as("模板文件不存在: %s", path.toAbsolutePath()).isTrue();
        String body = new String(Files.readAllBytes(path), StandardCharsets.UTF_8);
        return Json.readTree(body).path("template").path("mappings").path("properties");
    }

    /**
     * 切换前置条件：**同一份投影必须同时满足 v2 与 v3 模板**。
     *
     * <p>新旧链路切换的做法是给同步作业加 {@code --index-prefix}，让写入从
     * {@code *-v2-YYYYMM} 换到 v3 的 {@code *-YYYYMM}。此时文档内容一字未改，
     * 但模板从 v2 的 47/53/30 字段换成了 v3 的模板：v3 少一个字段（例如
     * {@code source_table}、{@code route_tolls}），strict 就会把**每一条**文档 400 掉。
     * 这个用例把「切换后会不会全量 400」提前到单测里回答。</p>
     */
    @Test
    void v3TemplatesMustAcceptV2Projection() throws Exception {
        for (TableSpec spec : SearchTables.all()) {
            // 5 类抓拍共用 snapshot-flow 模板，按索引基名归组，而不是按逻辑表名逐个列
            String v3File;
            if (spec.indexPrefix().startsWith("snapshot-flow")) {
                v3File = "snapshot_flow_template.json";
            } else if (spec.indexPrefix().startsWith("fee-records")) {
                v3File = "fee_records_template.json";
            } else if (spec.indexPrefix().startsWith("trail-fitting")) {
                v3File = "trail_fitting_template.json";
            } else {
                v3File = null;
            }
            assertThat(v3File).as("逻辑表 %s 找不到对应的 v3 模板", spec.logicalName()).isNotNull();

            Map<String, Object> doc = SearchDocumentMapper.toDocument(spec, syntheticRow(spec));
            assertThat(doc).as("表 %s 投影失败", spec.logicalName()).isNotNull();

            JsonNode properties = v3TemplateProperties(v3File);
            List<String> missing = new ArrayList<String>();
            for (String field : doc.keySet()) {
                if (!properties.has(field)) {
                    missing.add(field);
                }
            }
            assertThat(missing)
                    .as("表 %s 的投影字段未在 v3 模板 %s 中定义；切到 v3 索引后会整条 400 进 DLQ",
                            spec.logicalName(), v3File)
                    .isEmpty();
        }
    }

    private static JsonNode v3TemplateProperties(String file) throws Exception {
        Path path = Paths.get("..", "..", "pro-business-api", "src", "main", "resources", "es", "v3", file);
        assertThat(Files.exists(path)).as("v3 模板文件不存在: %s", path.toAbsolutePath()).isTrue();
        String body = new String(Files.readAllBytes(path), StandardCharsets.UTF_8);
        return Json.readTree(body).path("template").path("mappings").path("properties");
    }

    /** 覆盖 fieldMap 全部列 + 主键/时间 + 透传字段的一行。 */
    private static Map<String, Object> syntheticRow(TableSpec spec) {
        Map<String, Object> row = new LinkedHashMap<String, Object>();
        for (String column : spec.fieldMap().keySet()) {
            row.put(column, sampleValue(column, spec));
        }
        row.put(spec.keyColumn(), "K-1");
        row.put(spec.timeColumn(), LocalDateTime.of(2026, 12, 5, 10, 23, 0));
        for (String field : spec.passthroughFields()) {
            if (field.startsWith("route_") && !"route_truncated".equals(field)) {
                row.put(field, Arrays.asList("G1", "G2"));
            } else {
                row.put(field, 2);
            }
        }
        return row;
    }

    private static Object sampleValue(String column, TableSpec spec) {
        String lower = column.toLowerCase();
        if (lower.contains("plate") || lower.contains("vehicleid")) {
            return "粤B12345";
        }
        if (lower.contains("time")) {
            return LocalDateTime.of(2026, 12, 5, 10, 23, 0);
        }
        if (lower.equals("datauuid") || lower.endsWith("id") || lower.endsWith("code")) {
            return "X-1";
        }
        return 1;
    }
}

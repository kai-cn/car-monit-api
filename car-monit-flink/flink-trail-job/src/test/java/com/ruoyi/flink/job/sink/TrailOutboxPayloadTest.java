/*
 * @description Outbox payload 覆盖度测试。ES 模板是 dynamic=strict，它只拒绝「多字段」，
 *              不拒绝「少字段」——所以 payload 少字段时链路一声不响，只是检索永远查不到。
 *              这里把「payload 必须覆盖轨迹投影注册表的全部列」变成断言：
 *              以后往 SearchTables 加列、忘了改 sink，这个用例先红。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.job.sink;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.dict.Dictionary;
import com.ruoyi.flink.common.model.LocationInfo;
import com.ruoyi.flink.common.model.TrailFittingRow;
import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.ArrayList;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

class TrailOutboxPayloadTest {

    private static final TableSpec TRAIL = SearchTables.byLogical("trail");

    @Test
    void payloadMustCoverEveryProjectedColumn() throws Exception {
        TrailFittingRow row = fullRow();
        JsonNode payload = Json.readTree(TrailFittingJdbcSink.outboxPayload(row));

        List<String> missing = new ArrayList<String>();
        for (String column : TRAIL.fieldMap().keySet()) {
            if (!payload.hasNonNull(column)) {
                missing.add(column);
            }
        }
        assertThat(missing)
                .as("轨迹 outbox payload 缺少投影列，ES 文档会永久缺这些字段且无任何报错")
                .isEmpty();

        // 主键与业务时间必须能被下游按 Asia/Shanghai 还原，否则投影直接返回 null → DLQ
        assertThat(payload.get("cid").asText()).isEqualTo("C-1");
        assertThat(payload.get("extime").asText()).isEqualTo("2026-12-05 10:23:00");
    }

    @Test
    void payloadMustCarryPassthroughFields() throws Exception {
        JsonNode payload = Json.readTree(TrailFittingJdbcSink.outboxPayload(fullRow()));

        assertThat(payload.get("point_count").asInt()).isEqualTo(2);
        // 首末点时间取自轨迹点本身，用于「最后定位时间」排序
        assertThat(payload.get("first_capture_time").asText()).isEqualTo("2026-12-05T09:00:00.000+08:00");
        assertThat(payload.get("last_capture_time").asText()).isEqualTo("2026-12-05T10:00:00.000+08:00");
    }

    @Test
    void brokenPointMustNotBreakPayload() throws Exception {
        TrailFittingRow row = fullRow();
        row.setTrailpoints(new String[]{"not-a-json"});

        // 单点坏掉只该丢首末点时间，不能让整条 outbox 事件写不进去
        JsonNode payload = Json.readTree(TrailFittingJdbcSink.outboxPayload(row));
        assertThat(payload.hasNonNull("first_capture_time")).isFalse();
        assertThat(payload.get("point_count").asInt()).isEqualTo(1);
    }

    /**
     * 闭环：payload → 文档投影 → 模板。缺字段的坑上游用例已经盯住，
     * 这里再确认「多出来的字段」也不会出现——strict 模板下多一个字段整条文档 400 进 DLQ。
     */
    @Test
    void projectedDocumentMustFitStrictTemplate() throws Exception {
        JsonNode payload = Json.readTree(TrailFittingJdbcSink.outboxPayload(fullRow()));
        java.util.Map<String, Object> row = Json.read(payload.toString(), java.util.Map.class);

        java.util.Map<String, Object> doc = SearchDocumentMapper.toDocument(TRAIL, row);
        assertThat(doc).as("payload 无法投影成文档（缺主键或业务时间）").isNotNull();

        java.nio.file.Path path = java.nio.file.Paths.get("..", "deploy", "es", "v2-trail-fitting.json");
        String body = new String(java.nio.file.Files.readAllBytes(path), java.nio.charset.StandardCharsets.UTF_8);
        JsonNode properties = Json.readTree(body).path("template").path("mappings").path("properties");

        List<String> unknown = new ArrayList<String>();
        for (String field : doc.keySet()) {
            if (!properties.has(field)) {
                unknown.add(field);
            }
        }
        assertThat(unknown).as("文档字段未在 strict 模板中定义，会被 400 拒绝").isEmpty();
    }

    /**
     * 途经摘要必须真的进 payload。
     * <p>这段曾经踩过坑：摘要在聚合算子算好挂在 TrailFittingRow 的 transient 字段上，
     * 跨算子序列化时被丢掉，outbox 里 0 条带 route_gantries，链路上没有任何报错，
     * 表现为「按路段/门架查轨迹永远查不到」。现在由 sink 自己按 trailpoints 重算，
     * 这个用例把「重算后确实写进 payload」钉住。</p>
     */
    @Test
    void payloadMustCarryRouteSummary() throws Exception {
        JsonNode payload = Json.readTree(TrailFittingJdbcSink.outboxPayload(fullRow(), dictionary()));

        assertThat(payload.get("route_gantries")).isNotNull();
        assertThat(payload.get("route_gantries").get(0).asText()).isEqualTo("门架一");
        assertThat(payload.get("route_sections").get(0).asText()).isEqualTo("路段一");
        assertThat(payload.get("route_roads").get(0).asText()).isEqualTo("济广高速公路");
        assertThat(payload.get("route_orgs").get(0).asText()).isEqualTo("景德镇管理中心");
    }

    /** 没有字典时不能凭空造字段：ES 模板 strict，写错字段整条文档 400。 */
    @Test
    void payloadWithoutDictionaryMustNotInventRouteFields() throws Exception {        JsonNode payload = Json.readTree(TrailFittingJdbcSink.outboxPayload(fullRow(), null));
        assertThat(payload.has("route_gantries")).isFalse();
        assertThat(payload.has("route_sections")).isFalse();
        assertThat(payload.has("route_roads")).isFalse();
        assertThat(payload.has("route_orgs")).isFalse();
    }

    /**
     * 收费站必须进 payload 的派生数组。
     * <p>entollstationname/extollstationname 在 v2 模板是 index:false——文档里有值但查不到，
     * 于是「按收费站查轨迹」在 ES 侧恒 0 命中，导出直接不支持。派生 route_tolls 是唯一能让
     * 查询与导出同时落地的方式，这个用例把它钉住。
     */
    @Test
    void payloadMustCarryTollStations() throws Exception {
        JsonNode payload = Json.readTree(TrailFittingJdbcSink.outboxPayload(fullRow(), dictionary()));

        assertThat(payload.get("route_tolls")).isNotNull();
        assertThat(payload.get("route_tolls").size()).isEqualTo(2);
        assertThat(payload.get("route_tolls").get(0).asText()).isEqualTo("入口站");
        assertThat(payload.get("route_tolls").get(1).asText()).isEqualTo("出口站");
    }

    /** 出入口同名（绕城短途）只留一项，避免同一站名在数组里重复。 */
    @Test
    void tollStationsMustDeduplicate() {
        java.util.Map<String, Object> row = new java.util.LinkedHashMap<String, Object>();
        row.put("entollstationname", "南昌北");
        row.put("extollstationname", "南昌北");
        assertThat(SearchDocumentMapper.tollNames(row)).containsExactly("南昌北");
    }

    /** 空串按「没有值」处理：模拟器会写 ""，当成站名会造出空 term，把「无信息」伪装成「命中空站」。 */
    @Test
    void blankTollStationsMustNotCreateField() {
        java.util.Map<String, Object> row = new java.util.LinkedHashMap<String, Object>();
        row.put("entollstationname", "");
        row.put("extollstationname", "   ");
        assertThat(SearchDocumentMapper.tollNames(row)).isNull();

        assertThat(SearchDocumentMapper.tollNames(new java.util.LinkedHashMap<String, Object>())).isNull();
    }

    private static Dictionary dictionary() {
        Dictionary dictionary = new Dictionary(1L);
        RoadNetwork.Gantry gantry = new RoadNetwork.Gantry();
        gantry.setCode("G1");
        gantry.setName("门架一");
        gantry.setSectionName("路段一");
        gantry.setRoadName("济广高速公路");
        gantry.setOrgName("景德镇管理中心");
        gantry.setLon(113.1D);
        gantry.setLat(23.1D);
        dictionary.registerGantry(gantry, LocationInfo.fromGantry(gantry));
        return dictionary;
    }

    private static TrailFittingRow fullRow() {        TrailFittingRow row = new TrailFittingRow();
        row.setCid("C-1");
        row.setEnvehicleid("粤B12345");
        row.setExvehicleid("粤B12345");
        row.setEntime(Instant.parse("2026-12-05T01:00:00Z"));
        row.setExtime(Instant.parse("2026-12-05T02:23:00Z"));
        row.setEntollstationid("S-1");
        row.setExtollstationid("S-2");
        row.setEntollstationname("入口站");
        row.setExtollstationname("出口站");
        row.setEntolllaneid("L-1");
        row.setExtolllaneid("L-2");
        row.setEnaxlecount(6);
        row.setEnvehicleclass(3);
        row.setExvehicleclass(3);
        row.setEnvehicletype(11);
        row.setExvehicletype(11);
        row.setEnweight(48000);
        row.setExweight(47500);
        row.setTrailtype(1);
        row.setTrailpoints(new String[]{
                "{\"captureTime\":\"2026-12-05T09:00:00.000+08:00\",\"stateType\":\"ZdTrails:GantryCapture\","
                        + "\"platenumber\":\"粤B12345\",\"locationId\":\"G1\",\"pointUuid\":\"u1\"}",
                "{\"captureTime\":\"2026-12-05T10:00:00.000+08:00\",\"stateType\":\"exit\","
                        + "\"platenumber\":\"粤B12345\",\"locationCode\":\"S-2\",\"pointUuid\":\"u2\"}"});
        return row;
    }
}

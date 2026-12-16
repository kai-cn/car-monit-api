/*
 * @description 历史 ES 查询路径的字段翻译测试（P3-5）。
 *              v2/v3 模板里 platenumber / vehicleplate / envehicleid / 出入口站名都是
 *              index:false——老实现查 platenumber_keyword / entollstationname 会「成功返回 0 条」，
 *              看起来像「没数据」，实际是「不可检索」。这里钉住翻译后的字段名。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.base.service.optimization;

import co.elastic.clients.elasticsearch._types.query_dsl.Query;
import co.elastic.clients.json.JsonpUtils;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class ElasticsearchQueryServiceTest {

    @Test
    void fullPlateMustQueryPlateNorm() {
        Query q = ElasticsearchQueryService.buildPlateQuery("赣A12345");
        String dsl = JsonpUtils.toString(q);
        assertTrue(dsl.contains("\"plate_norm\""), dsl);
        assertTrue(dsl.contains("\"term\""), dsl);
        assertFalse(dsl.contains("platenumber_keyword"), "v2 模板没有该字段，查了必然 0 命中");
    }

    @Test
    void partialPlateMustUseNgramOrWildcard() {
        String mid = JsonpUtils.toString(ElasticsearchQueryService.buildPlateQuery("赣A123"));
        assertTrue(mid.contains("plate_norm.ngram"), mid);

        String shortPlate = JsonpUtils.toString(ElasticsearchQueryService.buildPlateQuery("赣A"));
        assertTrue(shortPlate.contains("\"wildcard\""), shortPlate);
        assertTrue(shortPlate.contains("plate_norm"), shortPlate);
    }

    @Test
    void stationNameMustQueryRouteTolls() {
        String dsl = JsonpUtils.toString(ElasticsearchQueryService.buildStationQuery("景德镇北"));
        assertTrue(dsl.contains("\"route_tolls\""), dsl);
        assertTrue(dsl.contains("\"wildcard\""), dsl);
        assertFalse(dsl.contains("entollstationname"), "index:false 字段查了恒 0 命中");
    }

    @Test
    void wildcardMetaCharactersMustBeEscaped() {
        assertEquals("a\\*b\\?c\\\\d", ElasticsearchQueryService.escapeWildcard("a*b?c\\d"));
    }
}

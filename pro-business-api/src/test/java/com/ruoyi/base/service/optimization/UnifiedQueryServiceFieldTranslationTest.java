package com.ruoyi.base.service.optimization;

import org.junit.jupiter.api.Test;

import java.util.Map;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

/**
 * 锁定轨迹维度的 ES 字段翻译口径。
 *
 * <p>背景（06 文档 §15.6）：{@code entollstationname/extollstationname} 在 v2 模板是
 * {@code index:false}，ES 里查不到——按收费站查轨迹曾被迫降级 MySQL like，导出则直接
 * 「不支持」。v0.4 起 Flink 派生 {@code route_tolls} keyword 数组，查询与导出都走 ES。
 *
 * <p>这个用例防的是「改回 null」这类回归：一旦翻译值为 null，导出会任务 FAILED，
 * 查询会静默走 MySQL 降级（慢一个数量级），而接口本身不报错，很难在联调时发现。
 */
class UnifiedQueryServiceFieldTranslationTest {

    @Test
    void trailTollNameMapsToDerivedArray() {
        Map<String, String> translation =
                UnifiedQueryService.buildFieldTranslation(UnifiedQueryService.DataSource.TRAIL);

        assertEquals("route_tolls", translation.get("tollname"));
        // 途经四维同样走派生数组：物理表没有这些列，套 SQL 会生成非法列名
        assertEquals("route_sections", translation.get("sectionname"));
        assertEquals("route_gantries", translation.get("gantryname"));
        assertEquals("route_roads", translation.get("roadname"));
        assertEquals("route_orgs", translation.get("orgname"));
        // 车牌：envehicleid 是 index:false，必须用 plate_norm
        assertEquals("plate_norm", translation.get("platenumber"));
    }

    /** 三类数据源都不能出现 null：null 在导出侧等于「该维度不支持」。 */
    @Test
    void noDimensionIsMarkedUnsearchable() {
        for (UnifiedQueryService.DataSource ds : UnifiedQueryService.DataSource.values()) {
            Map<String, String> translation = UnifiedQueryService.buildFieldTranslation(ds);
            for (String field : new String[]{"platenumber", "orgname", "sectionname",
                    "roadname", "gantryname", "tollname"}) {
                assertNotNull(translation.get(field), ds + " 的维度 " + field + " 未映射到 ES 字段");
            }
        }
    }

    /** 快照/收费流水仍用物理列名，不能被轨迹的派生映射带跑偏。 */
    @Test
    void snapshotAndFeeKeepPhysicalFields() {
        Map<String, String> snapshot =
                UnifiedQueryService.buildFieldTranslation(UnifiedQueryService.DataSource.SNAPSHOT);
        assertEquals("platenumber", snapshot.get("platenumber"));
        assertEquals("tollname", snapshot.get("tollname"));

        Map<String, String> fee =
                UnifiedQueryService.buildFieldTranslation(UnifiedQueryService.DataSource.FEE);
        assertEquals("vehicleplate", fee.get("platenumber"));
        assertEquals("tollname", fee.get("tollname"));
    }
}

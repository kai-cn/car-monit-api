/*
 * @description 轨迹 outbox payload 的唯一构造入口。ES 模板是 dynamic=strict，它只拒绝「多字段」，
 *              不拒绝「少字段」——payload 少字段时链路一声不响，只是那些字段永远检索不到。
 *              曾经有两个生产端（Flink sink 与变更模拟器）各写一份手抄字段表，很快就漂成
 *              18 列 vs 8 列。这里把「字段清单」收敛到一处：谁写 outbox 都必须走这个类。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.cdc;

import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 轨迹 outbox payload 构造器（无状态）。
 */
public final class TrailOutboxPayload {

    /** 轨迹投影注册表：payload 字段就是这里的 key 集合，改注册表即改 payload。 */
    private static final TableSpec TRAIL = SearchTables.byLogical("trail");

    private TrailOutboxPayload() {
    }

    /**
     * 按投影注册表裁剪出一份 payload。
     *
     * @param columns          行数据，key 为**表列名**（不是文档字段名）；时间用 {@code yyyy-MM-dd HH:mm:ss}
     * @param pointCount       轨迹点个数
     * @param firstCaptureTime 首个轨迹点的采集时间（可空）
     * @param lastCaptureTime  末个轨迹点的采集时间（可空）
     */
    public static String of(Map<String, Object> columns, int pointCount,
                            String firstCaptureTime, String lastCaptureTime) {
        return of(columns, pointCount, firstCaptureTime, lastCaptureTime, null, null, null, null, false);
    }

    /**
     * 带途经摘要的版本。ES 侧 {@code route_gantries/route_sections} 是 keyword 数组，
     * 前端「按路段/门架名称模糊查轨迹」完全依赖它们；缺了不会报错（strict 只拒多不拒少），
     * 只会表现为「这条轨迹怎么都搜不到」，所以必须由生产者显式给出。
     *
     * @param routeGantries 途经门架名称（按行驶顺序，已去重）
     * @param routeSections 途经路段名称（按行驶顺序，已去重）
     * @param truncated     是否因超长被截断（true 时前端要提示「仅显示前 N 个」）
     */
    public static String of(Map<String, Object> columns, int pointCount,
                            String firstCaptureTime, String lastCaptureTime,
                            java.util.List<String> routeGantries, java.util.List<String> routeSections,
                            java.util.List<String> routeRoads, java.util.List<String> routeOrgs,
                            boolean truncated) {
        Map<String, Object> payload = new LinkedHashMap<String, Object>();
        for (String column : TRAIL.fieldMap().keySet()) {
            Object value = columns.get(column);
            if (value != null) {
                payload.put(column, value);
            }
        }
        payload.put("point_count", pointCount);
        if (firstCaptureTime != null) {
            payload.put("first_capture_time", firstCaptureTime);
        }
        if (lastCaptureTime != null) {
            payload.put("last_capture_time", lastCaptureTime);
        }
        if (routeGantries != null && !routeGantries.isEmpty()) {
            payload.put("route_gantries", routeGantries);
        }
        if (routeSections != null && !routeSections.isEmpty()) {
            payload.put("route_sections", routeSections);
        }
        // 轨迹表没有 org/road 列，前端按「管理中心/路段」模糊查时只能靠这两个派生数组
        if (routeRoads != null && !routeRoads.isEmpty()) {
            payload.put("route_roads", routeRoads);
        }
        if (routeOrgs != null && !routeOrgs.isEmpty()) {
            payload.put("route_orgs", routeOrgs);
        }
        // 收费站：entollstationname/extollstationname 在 v2 模板 index:false，ES 侧不可检索；
        // 派生 route_tolls 让「按收费站查轨迹」在 ES 与导出都能落地（原先查询降级 MySQL、导出直接不支持）。
        java.util.List<String> tolls = com.ruoyi.flink.common.search.SearchDocumentMapper.tollNames(columns);
        if (tolls != null) {
            payload.put("route_tolls", tolls);
        }
        // 只有真的截断了才写：写 false 会让「无途经信息」和「未截断」两种状态在文档里混在一起
        if (truncated) {
            payload.put("route_truncated", Boolean.TRUE);
        }
        return Json.write(payload);
    }

    /** payload 必须覆盖的列（供测试与调用方自检）。 */
    public static Iterable<String> requiredColumns() {
        return TRAIL.fieldMap().keySet();
    }
}

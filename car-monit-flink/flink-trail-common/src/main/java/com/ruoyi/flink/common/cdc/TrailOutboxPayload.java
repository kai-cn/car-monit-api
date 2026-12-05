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
        return Json.write(payload);
    }

    /** payload 必须覆盖的列（供测试与调用方自检）。 */
    public static Iterable<String> requiredColumns() {
        return TRAIL.fieldMap().keySet();
    }
}

/*
 * @description Debezium JSON → v2 契约。处理 op 映射、LSN/提交时间提取，以及
 *              `USING INDEX` 下 DELETE 只有主键（无业务时间）的兜底：
 *              删除事件不依赖月份，由消费端对该表所有月索引做有界删除。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.cdc;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import com.ruoyi.flink.common.cdc.ChangeEventBuilder;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;

import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 记录映射器。
 */
public final class JsonRecordMapper {

    private final AtomicLong sequence = new AtomicLong();

    @SuppressWarnings("unchecked")
    public ChangeEvent map(String json) throws Exception {
        Map<String, Object> root = Json.mapper().readValue(json, Map.class);
        Map<String, Object> source = (Map<String, Object>) root.get("source");
        if (source == null) {
            return null;
        }
        String physical = str(source.get("table"));
        TableSpec spec = SearchTables.byPhysical(physical);
        if (spec == null) {
            return null;
        }
        String op = mapOp(str(root.get("op")));
        if (op == null) {
            return null;
        }
        Map<String, Object> row = (Map<String, Object>) ("DELETE".equals(op) ? root.get("before") : root.get("after"));
        long lsn = number(source.get("lsn"));
        long commitMs = number(source.get("ts_ms"));
        String eventId = "cdc:" + spec.logicalName() + ":" + lsn + ":" + sequence.incrementAndGet();

        ChangeEvent event = ChangeEventBuilder.build(spec, row, op, lsn, commitMs, "cdc", eventId);
        if (event == null && "DELETE".equals(op) && row != null) {
            Object pk = row.get(spec.keyColumn());
            if (pk != null) {
                event = new ChangeEvent();
                event.setEventId(eventId);
                event.setSource("cdc");
                event.setTable(spec.logicalName());
                event.setOperation("DELETE");
                event.setPrimaryKey(String.valueOf(pk));
                event.setEventTimeMillis(commitMs);
                event.setEventTime(java.time.Instant.ofEpochMilli(commitMs).toString());
                event.setCommitTime(java.time.Instant.ofEpochMilli(commitMs).toString());
                event.setSourceSeq(lsn);
            }
        }
        return event;
    }

    private static String mapOp(String op) {
        if ("c".equals(op) || "r".equals(op)) {
            return "INSERT";
        }
        if ("u".equals(op)) {
            return "UPDATE";
        }
        if ("d".equals(op)) {
            return "DELETE";
        }
        return null;
    }

    private static long number(Object value) {
        if (value instanceof Number) {
            return ((Number) value).longValue();
        }
        return value == null ? 0L : Long.parseLong(String.valueOf(value));
    }

    private static String str(Object value) {
        return value == null ? null : String.valueOf(value);
    }
}

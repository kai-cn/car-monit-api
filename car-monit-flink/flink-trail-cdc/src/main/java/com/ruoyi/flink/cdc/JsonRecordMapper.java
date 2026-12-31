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
        // Debezium 的 JSON converter 给的是信封 {schema, payload}，真正的 op/source/after 在 payload 里。
        // 之前直接读 root.source，永远取不到 → 每条真实变更都被判 unmapped_record 丢进 DLQ，
        // 表现是「CDC 进程在跑、slot 在推进、ES 一条数据都没有」。必须显式拆信封。
        Object payload = root.get("payload");
        if (payload instanceof Map && root.containsKey("schema")) {
            root = (Map<String, Object>) payload;
        }
        if (root == null) {
            // 墓碑（DELETE 且 tombstones.on.delete=false 时不会出现）与心跳都走这里
            return null;
        }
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
        // CDC 在 Hydrator 整行回查之前先做一次 ChangeEventBuilder 预投影：opt2 物理列是下划线命名，
        // 而 weight 规格用驼峰别名（checkTime/plateNo/plateColorCode），不补别名会被误判「缺时间/主键」丢进 DLQ。
        if ("weight".equals(spec.logicalName()) && row != null) {
            Map<String, Object> aliased = new java.util.LinkedHashMap<String, Object>(row);
            if (aliased.get("checkTime") == null) {
                aliased.put("checkTime", row.get("check_time"));
            }
            if (aliased.get("plateNo") == null) {
                aliased.put("plateNo", row.get("plate"));
            }
            if (aliased.get("plateColorCode") == null) {
                aliased.put("plateColorCode", row.get("plate_color"));
            }
            row = aliased;
        }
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

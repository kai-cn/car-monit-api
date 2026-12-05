/*
 * @description 变更事件构造：把「物理行 + 操作 + 序号」转成契约事件。CDC 与 Outbox 共用，
 *              保证两条链路产出的 payload 完全一致（payload 即目标 ES 文档）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.cdc;

import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.TableSpec;

import java.time.Instant;
import java.util.Map;

/**
 * 事件构造器。
 */
public final class ChangeEventBuilder {

    private ChangeEventBuilder() {
    }

    /**
     * @param spec      表规格
     * @param row       行（DELETE 时传 before 镜像）
     * @param operation INSERT/UPDATE/DELETE
     * @param seq       单调版本号（CDC=LSN，Outbox=id）
     * @param commitMs  提交时间 epoch millis
     * @param source    cdc/outbox
     * @param eventId   幂等键
     * @return 事件；行无法投影（缺主键/业务时间）返回 null，调用方必须进 DLQ
     */
    public static ChangeEvent build(TableSpec spec, Map<String, Object> row, String operation,
                                    long seq, long commitMs, String source, String eventId) {
        Map<String, Object> doc = SearchDocumentMapper.toDocument(spec, row);
        if (doc == null) {
            return null;
        }
        Long time = SearchDocumentMapper.businessTimeOf(spec, row);
        if (time == null) {
            return null;
        }
        ChangeEvent event = new ChangeEvent();
        event.setEventId(eventId);
        event.setSource(source);
        event.setTable(spec.logicalName());
        event.setOperation(operation);
        event.setPrimaryKey(String.valueOf(doc.get(spec.keyColumn().equals("cid") ? "cid" : "big_id")));
        event.setEventTimeMillis(time);
        event.setEventTime(Instant.ofEpochMilli(time).toString());
        event.setCommitTime(Instant.ofEpochMilli(commitMs).toString());
        event.setSourceSeq(seq);
        if (!"DELETE".equals(operation)) {
            event.setPayload(doc);
        }
        return event;
    }
}

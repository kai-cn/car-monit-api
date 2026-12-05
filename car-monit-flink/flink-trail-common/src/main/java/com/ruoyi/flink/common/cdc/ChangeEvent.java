/*
 * @description 变更事件契约（Kafka search-sync 的 value）。CDC 与 Outbox 两条采集链路
 *              必须产出同一结构，消费端只认这一份 schema；字段语义见 docs/flink/10 第 5 节。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.cdc;

import com.fasterxml.jackson.annotation.JsonIgnore;

import java.util.Map;

/**
 * 一条行级变更事件。
 */
public class ChangeEvent {

    /** 契约版本；不兼容变更才递增。当前为 v2（docs/flink/10 §5.1）。 */
    private int schemaVersion = 2;
    /** 幂等键。 */
    private String eventId;
    /** cdc / outbox。 */
    private String source;
    /** 逻辑表名（SearchTables 注册名）。 */
    private String table;
    /** INSERT / UPDATE / DELETE。 */
    private String operation;
    /** 目标文档 _id。 */
    private String primaryKey;
    /** 业务时间 ISO-8601（仅排障，消费端不读）。 */
    private String eventTime;
    /** 业务时间 epoch millis（权威，决定月索引）。 */
    private long eventTimeMillis;
    /** 事务提交时间 ISO-8601。 */
    private String commitTime;
    /** 同一事件源内单调的版本号（CDC=LSN，Outbox=自增 id）。 */
    private long sourceSeq;
    /** 变更后整行投影；DELETE 为 null。字段名与 ES 模板一致。 */
    private Map<String, Object> payload;

    public int getSchemaVersion() {
        return schemaVersion;
    }

    public void setSchemaVersion(int schemaVersion) {
        this.schemaVersion = schemaVersion;
    }

    public String getEventId() {
        return eventId;
    }

    public void setEventId(String eventId) {
        this.eventId = eventId;
    }

    public String getSource() {
        return source;
    }

    public void setSource(String source) {
        this.source = source;
    }

    public String getTable() {
        return table;
    }

    public void setTable(String table) {
        this.table = table;
    }

    public String getOperation() {
        return operation;
    }

    public void setOperation(String operation) {
        this.operation = operation;
    }

    public String getPrimaryKey() {
        return primaryKey;
    }

    public void setPrimaryKey(String primaryKey) {
        this.primaryKey = primaryKey;
    }

    public String getEventTime() {
        return eventTime;
    }

    public void setEventTime(String eventTime) {
        this.eventTime = eventTime;
    }

    public long getEventTimeMillis() {
        return eventTimeMillis;
    }

    public void setEventTimeMillis(long eventTimeMillis) {
        this.eventTimeMillis = eventTimeMillis;
    }

    public String getCommitTime() {
        return commitTime;
    }

    public void setCommitTime(String commitTime) {
        this.commitTime = commitTime;
    }

    public long getSourceSeq() {
        return sourceSeq;
    }

    public void setSourceSeq(long sourceSeq) {
        this.sourceSeq = sourceSeq;
    }

    public Map<String, Object> getPayload() {
        return payload;
    }

    public void setPayload(Map<String, Object> payload) {
        this.payload = payload;
    }

    @JsonIgnore
    public boolean isDelete() {
        return "DELETE".equals(operation);
    }

    @Override
    public String toString() {
        return "ChangeEvent{" + table + "/" + operation + " id=" + primaryKey + " seq=" + sourceSeq + "}";
    }
}

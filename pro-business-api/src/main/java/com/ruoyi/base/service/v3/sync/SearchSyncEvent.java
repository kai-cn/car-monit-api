package com.ruoyi.base.service.v3.sync;

import com.fasterxml.jackson.annotation.JsonIgnore;
import com.fasterxml.jackson.annotation.JsonProperty;

import java.util.Map;

/**
 * GaussDB -> ES 同步事件（Outbox payload / Kafka search-sync 消息体）。
 *
 * <p><b>契约 v2</b>（与 Flink {@code com.ruoyi.flink.common.cdc.ChangeEvent} 完全一致，
 * 见 docs/flink/10 §5.1）：字段为 {@code schemaVersion/eventId/source/table/operation/
 * primaryKey/eventTimeMillis/sourceSeq/commitTime/payload}。CDC 与 Outbox 两条采集链路
 * 必须产出同一结构，消费端（Flink SearchSyncJob 与 API 内置 SearchSyncConsumer）
 * 共用这一份 schema，否则 Flink 侧会以 {@code invalid_event - bad operation=null} 整批进 DLQ。</p>
 *
 * <p>{@code _id} 规则：抓拍/收费 = big_id，轨迹 = cid（设计 §4.2.4）。
 * 事件至少一次投递，靠幂等 _id 收敛重复。</p>
 */
public class SearchSyncEvent {

    /** 契约版本：固定 2（消费端按 2 校验）。 */
    private int schemaVersion = 2;

    /** 事件唯一 ID（Outbox 唯一键，用于去重）。 */
    private String eventId;

    /** 事件源：outbox / cdc。 */
    private String source = "outbox";

    /** 逻辑表名：trail / snapshot / fee / car_warning（SearchTables 注册名）。 */
    private String table;

    /** 操作类型：INSERT / UPDATE / DELETE（Flink 消费端只认这三个值）。 */
    private String operation;

    /** 目标文档 _id：big_id（抓拍/收费）或 cid（轨迹）。 */
    private String primaryKey;

    /** 同一事件源内单调的版本号：Outbox = 自增 id；同时作为 ES external_gte 版本。 */
    private long sourceSeq;

    /** 业务时间（epoch millis），权威字段，决定月索引。 */
    private long eventTimeMillis;

    /** 事务提交时间 ISO-8601（仅排障，消费端不读）。 */
    private String commitTime;

    /** ES 展示字段；为空时消费者按 primaryKey + 时间回查 GaussDB。 */
    private Map<String, Object> payload;

    /** 兼容旧调用方的别名：主键即 {@link #primaryKey}。 */
    @JsonIgnore
    public String getPk() {
        return primaryKey;
    }

    /** 兼容旧调用方的别名：把 v2 操作码折叠为 Outbox 单字符码（I/U/D）。 */
    @JsonIgnore
    public String getOp() {
        if ("DELETE".equalsIgnoreCase(operation)) {
            return "D";
        }
        if ("UPDATE".equalsIgnoreCase(operation)) {
            return "U";
        }
        return "I";
    }

    /** 兼容旧调用方的别名：业务时间毫秒。 */
    @JsonIgnore
    public Long getEventTime() {
        return eventTimeMillis;
    }

    /** 写入侧别名：把 Outbox 单字符码规范成 v2 操作码。 */
    @JsonProperty("op")
    public void setOp(String op) {
        this.operation = toOperation(op);
    }

    /** 写入侧别名：设置主键。 */
    @JsonProperty("pk")
    public void setPk(String pk) {
        this.primaryKey = pk;
    }

    /** 写入侧别名：设置业务时间毫秒。 */
    @JsonProperty("eventTime")
    public void setEventTime(Long eventTime) {
        this.eventTimeMillis = eventTime == null ? 0L : eventTime;
    }

    /** Outbox 单字符码（I/U/D）或完整操作码（INSERT/UPDATE/DELETE）统一成 v2 操作码。 */
    public static String toOperation(String raw) {
        if (raw == null) {
            return "INSERT";
        }
        String v = raw.trim().toUpperCase();
        if (v.isEmpty() || "I".equals(v) || "INSERT".equals(v) || "C".equals(v) || "CREATE".equals(v)) {
            return "INSERT";
        }
        if ("U".equals(v) || "UPDATE".equals(v)) {
            return "UPDATE";
        }
        if ("D".equals(v) || "DELETE".equals(v)) {
            return "DELETE";
        }
        return v;
    }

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
        this.operation = toOperation(operation);
    }

    public String getPrimaryKey() {
        return primaryKey;
    }

    public void setPrimaryKey(String primaryKey) {
        this.primaryKey = primaryKey;
    }

    public long getSourceSeq() {
        return sourceSeq;
    }

    public void setSourceSeq(long sourceSeq) {
        this.sourceSeq = sourceSeq;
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

    public Map<String, Object> getPayload() {
        return payload;
    }

    public void setPayload(Map<String, Object> payload) {
        this.payload = payload;
    }

    @Override
    public String toString() {
        return "SearchSyncEvent{" + table + "/" + operation + " id=" + primaryKey
                + " seq=" + sourceSeq + "}";
    }
}

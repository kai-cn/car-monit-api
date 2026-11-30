package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;

/**
 * 死信记录：解析失败、字段非法、重复冲突、队列溢出、迟到事件统一结构。
 */
@Data
public class DlqRecord implements Serializable {

    private static final long serialVersionUID = 1L;

    public static final String TYPE_PARSE = "PARSE_ERROR";
    public static final String TYPE_INVALID = "INVALID_EVENT";
    public static final String TYPE_CONFLICT = "DUPLICATE_CONFLICT";
    public static final String TYPE_OVERFLOW = "PENDING_OVERFLOW";
    public static final String TYPE_LATE = "LATE_EVENT";

    private String errorType;
    private String errorCode;
    private String errorReason;
    private String eventId;
    private String pointUuid;
    private String stateType;
    private String plateKey;
    private String rawMessage;
    private long timestamp;

    public DlqRecord() {
        this.timestamp = System.currentTimeMillis();
    }

    public DlqRecord(String errorType, String errorCode, String errorReason) {
        this();
        this.errorType = errorType;
        this.errorCode = errorCode;
        this.errorReason = errorReason;
    }

    public String targetTopic(String parseTopic, String invalidTopic, String conflictTopic,
                              String overflowTopic, String lateTopic) {
        if (TYPE_PARSE.equals(errorType)) {
            return parseTopic;
        }
        if (TYPE_CONFLICT.equals(errorType)) {
            return conflictTopic;
        }
        if (TYPE_OVERFLOW.equals(errorType)) {
            return overflowTopic;
        }
        if (TYPE_LATE.equals(errorType)) {
            return lateTopic;
        }
        return invalidTopic;
    }
}

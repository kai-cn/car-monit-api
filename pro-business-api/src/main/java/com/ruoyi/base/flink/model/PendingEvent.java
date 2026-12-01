package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;

/** 乱序待重试事件。 */
@Data
public class PendingEvent implements Serializable {

    private static final long serialVersionUID = 1L;

    private TrafficEvent event;
    private int retryCount;
    private long firstSeen;
    private long lastSeen;
}

package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;

@Data
public class PendingEvent implements Serializable {
    private static final long serialVersionUID = 1L;

    private StandardTrafficEvent event;
    private int retryCount;
    private long firstSeenTime;
    private long lastRetryTime;

    public PendingEvent() {
    }

    public PendingEvent(StandardTrafficEvent event, long now) {
        this.event = event;
        this.firstSeenTime = now;
        this.lastRetryTime = now;
    }
}

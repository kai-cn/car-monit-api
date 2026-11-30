package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;

/**
 * 待处理事件：乱序 / 当前轨迹容纳不下的点先入有界队列，每 60 秒重试。
 *
 * <p>队列长度与重试次数均有上限，超限写 overflow/late DLQ，绝不静默丢弃。</p>
 */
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

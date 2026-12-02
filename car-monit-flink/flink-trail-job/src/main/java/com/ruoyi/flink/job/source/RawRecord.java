/*
 * @description Kafka 原始记录载体。保留 topic/partition/offset，是为了让 DLQ 能精确定位
 *              「哪一条消息在哪个位点解析失败」——只记录消息体在 70 万/日的流量下无法排查。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.source;

import java.io.Serializable;

/**
 * 带位点信息的 Kafka 记录。
 */
public class RawRecord implements Serializable {

    private static final long serialVersionUID = 1L;

    private String value;
    private String topic;
    private int partition;
    private long offset;
    private long kafkaTimestamp;

    public RawRecord() {
    }

    public RawRecord(String value, String topic, int partition, long offset, long kafkaTimestamp) {
        this.value = value;
        this.topic = topic;
        this.partition = partition;
        this.offset = offset;
        this.kafkaTimestamp = kafkaTimestamp;
    }

    public String getValue() {
        return value;
    }

    public void setValue(String value) {
        this.value = value;
    }

    public String getTopic() {
        return topic;
    }

    public void setTopic(String topic) {
        this.topic = topic;
    }

    public int getPartition() {
        return partition;
    }

    public void setPartition(int partition) {
        this.partition = partition;
    }

    public long getOffset() {
        return offset;
    }

    public void setOffset(long offset) {
        this.offset = offset;
    }

    public long getKafkaTimestamp() {
        return kafkaTimestamp;
    }

    public void setKafkaTimestamp(long kafkaTimestamp) {
        this.kafkaTimestamp = kafkaTimestamp;
    }
}

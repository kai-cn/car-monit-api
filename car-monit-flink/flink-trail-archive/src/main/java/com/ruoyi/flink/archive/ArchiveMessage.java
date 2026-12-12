package com.ruoyi.flink.archive;

import java.io.Serializable;

/**
 * Kafka 消息 + 位点。
 *
 * <p><b>为什么不用 valueOnly</b>：Bronze 的 {@code kafka_topic/partition/offset}、
 * {@code raw_ref} 与 {@code dedupe_key} 第二条规则都依赖位点；丢了位点等于丢了
 * 去重依据和可追溯性。所以在反序列化阶段就把位点带进来，而不是在算子里面猜。
 *
 * @author A-流
 * @since T-05
 */
public class ArchiveMessage implements Serializable {

    private static final long serialVersionUID = 1L;

    /** 消息体（UTF-8 JSON）。 */
    public String value;

    /** 主题。 */
    public String topic;

    /** 分区。 */
    public int partition;

    /** 位点。 */
    public long offset;

    public ArchiveMessage() {
        // Flink POJO
    }

    /**
     * 构造。
     *
     * @param value     消息体
     * @param topic     主题
     * @param partition 分区
     * @param offset    位点
     */
    public ArchiveMessage(String value, String topic, int partition, long offset) {
        this.value = value;
        this.topic = topic;
        this.partition = partition;
        this.offset = offset;
    }

    @Override
    public String toString() {
        return topic + "-" + partition + "@" + offset;
    }
}

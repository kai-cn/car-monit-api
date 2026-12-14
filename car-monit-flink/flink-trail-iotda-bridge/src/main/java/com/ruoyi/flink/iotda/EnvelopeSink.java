/*
 * @description 契约信封的落地目标抽象。抽出接口的唯一目的是让桥接能切换「写 Kafka」与
 *              「只打印」两种落地方式，后者用于没有 Kafka 的现场排障与分段联调。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import java.util.Map;

/**
 * 契约信封落地端。
 *
 * <p>实现方必须如实回传「是否写成功」：AMQP 消费端用它决定是否 ack。返回 {@code true}
 * 但实际没落地，等于丢数据；返回 {@code false} 但实际已落地，只是重复投递（下游按
 * {@code sourceKey} 幂等，可接受）。两害相权，宁可多投不可丢。</p>
 */
public interface EnvelopeSink extends AutoCloseable {

    /**
     * 落地一条契约信封。
     *
     * @param envelope 由 {@link EnvelopeMapper} 产出
     * @return true 表示已确认落地，可以 ack；false 表示失败，不得 ack
     */
    boolean send(Map<String, Object> envelope);

    /**
     * 记录一条无法处理的消息。
     *
     * <p>本方法自身失败不得抛出——否则一条毒消息会把整个消费停摆。实现方至少要保证
     * 失败时把原始报文打进日志。</p>
     *
     * @param rawBody    原始消息体
     * @param reasonCode 失败分类码（{@code PARSE_FAILED} / {@code UNKNOWN_EVENT_TYPE} 等）
     * @param detail     详细原因
     */
    void deadLetter(String rawBody, String reasonCode, String detail);

    /** 冲刷缓冲区。 */
    void flush();

    long sentCount();

    long failedCount();

    long deadLetteredCount();

    @Override
    void close();
}

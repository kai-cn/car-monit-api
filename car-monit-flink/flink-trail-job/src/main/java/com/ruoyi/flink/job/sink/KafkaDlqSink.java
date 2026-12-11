/*
 * @description DLQ Kafka Sink（解析侧 side-output 流）。写入失败必须让作业失败
 *              （抛出异常触发 checkpoint 回放），绝不能吞异常后继续提交 offset——
 *              那会造成不可恢复的数据丢失。发送逻辑统一委托 {@link DlqPublisher}，
 *              与 JDBC sink 的入库侧拒绝共用同一套语义（BUG-06 收尾项）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.config.PipelineOptions;
import org.apache.flink.api.connector.sink2.Sink;
import org.apache.flink.api.connector.sink2.SinkWriter;
import org.apache.flink.api.connector.sink2.WriterInitContext;

/**
 * 死信投递（Sink V2）。
 *
 * <p>无缓冲：每条记录即时投递，flush 为空操作。DLQ 是排障通道，宁可慢也不能攒批。</p>
 */
public class KafkaDlqSink implements Sink<DlqRecord>, SinkWriter<DlqRecord> {

    private static final long serialVersionUID = 1L;

    private final PipelineOptions options;
    private final String topic;
    private transient DlqPublisher publisher;

    public KafkaDlqSink(PipelineOptions options, String topic) {
        this.options = options;
        this.topic = topic;
    }

    @Override
    public SinkWriter<DlqRecord> createWriter(WriterInitContext context) {
        publisher = new DlqPublisher(options.kafkaBootstrap(), topic,
                "trail-dlq-" + context.getTaskInfo().getIndexOfThisSubtask());
        publisher.open();
        return this;
    }

    @Override
    public void write(DlqRecord value, SinkWriter.Context context) {
        publisher.publish(value);
    }

    @Override
    public void flush(boolean endOfInput) {
        // 无缓冲
    }

    @Override
    public void close() {
        if (publisher != null) {
            publisher.close();
        }
    }
}

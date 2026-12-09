/*
 * @description DLQ Kafka Sink（解析侧 side-output 流）。写入失败必须让作业失败
 *              （抛出异常触发 checkpoint 回放），绝不能吞异常后继续提交 offset——
 *              那会造成不可恢复的数据丢失。发送逻辑统一委托 {@link DlqPublisher}，
 *              与 JDBC sink 的入库侧拒绝共用同一套语义（BUG-06 收尾项）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.sink;

import org.apache.flink.api.common.functions.OpenContext;
import com.ruoyi.flink.common.config.PipelineOptions;
import org.apache.flink.streaming.api.functions.sink.legacy.RichSinkFunction;

/**
 * 死信投递。
 */
public class KafkaDlqSink extends RichSinkFunction<DlqRecord> {

    private static final long serialVersionUID = 1L;

    private final PipelineOptions options;
    private final String topic;
    private transient DlqPublisher publisher;

    public KafkaDlqSink(PipelineOptions options, String topic) {
        this.options = options;
        this.topic = topic;
    }

    @Override
    public void open(OpenContext parameters) {
        publisher = new DlqPublisher(options.kafkaBootstrap(), topic,
                "trail-dlq-" + getRuntimeContext().getTaskInfo().getIndexOfThisSubtask());
        publisher.open();
    }

    @Override
    public void invoke(DlqRecord value, Context context) {
        publisher.publish(value);
    }

    @Override
    public void close() {
        if (publisher != null) {
            publisher.close();
        }
    }
}

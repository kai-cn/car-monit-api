/*
 * @description DLQ Kafka Sink。写入失败必须让作业失败（抛出异常触发 checkpoint 回放），
 *              绝不能吞异常后继续提交 offset——那会造成不可恢复的数据丢失。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;

import java.util.Properties;
import java.util.concurrent.TimeUnit;

/**
 * 死信投递。
 */
public class KafkaDlqSink extends RichSinkFunction<DlqRecord> {

    private static final long serialVersionUID = 1L;

    private final PipelineOptions options;
    private final String topic;
    private transient KafkaProducer<String, String> producer;

    public KafkaDlqSink(PipelineOptions options, String topic) {
        this.options = options;
        this.topic = topic;
    }

    @Override
    public void open(Configuration parameters) {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, options.kafkaBootstrap());
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, "true");
        props.put(ProducerConfig.RETRIES_CONFIG, String.valueOf(Integer.MAX_VALUE));
        props.put(ProducerConfig.LINGER_MS_CONFIG, "0");
        props.put(ProducerConfig.CLIENT_ID_CONFIG, "trail-dlq-" + getRuntimeContext().getIndexOfThisSubtask());
        producer = new KafkaProducer<String, String>(props);
    }

    @Override
    public void invoke(DlqRecord value, Context context) {
        String key = value.getEventId() == null ? String.valueOf(value.getKafkaOffset()) : value.getEventId();
        try {
            producer.send(new ProducerRecord<String, String>(topic, key, Json.write(value)))
                    .get(30, TimeUnit.SECONDS);
        } catch (Exception e) {
            throw new IllegalStateException("DLQ 写入失败，作业将失败以触发 checkpoint 回放", e);
        }
    }

    @Override
    public void close() {
        if (producer != null) {
            producer.flush();
            producer.close();
        }
    }
}

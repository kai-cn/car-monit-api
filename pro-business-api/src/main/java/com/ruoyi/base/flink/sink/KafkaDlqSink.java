package com.ruoyi.base.flink.sink;

import com.ruoyi.base.flink.config.TrailJobConfig;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;

import java.util.Properties;

/** 解析/处理异常 DLQ：未配置 Kafka DLQ Topic 时仅记录日志。 */
@Slf4j
public class KafkaDlqSink extends RichSinkFunction<String> {

    private static final long serialVersionUID = 1L;

    private final TrailJobConfig config;
    private final String category;
    private transient KafkaProducer<String, String> producer;

    public KafkaDlqSink(TrailJobConfig config, String category) {
        this.config = config;
        this.category = category;
    }

    @Override
    public void open(Configuration parameters) {
        String topic = config.getKafkaDlqTopic();
        if (!config.isDlqEnabled() || topic == null || topic.trim().isEmpty()) {
            return;
        }
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, config.getKafkaBootstrapServers());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.RETRIES_CONFIG, "3");
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        producer = new KafkaProducer<>(props);
    }

    @Override
    public void invoke(String value, Context context) {
        if (producer == null) {
            log.warn("[DLQ-{}] {}", category, value);
            return;
        }
        producer.send(new ProducerRecord<>(config.getKafkaDlqTopic(), category, value));
    }

    @Override
    public void close() {
        if (producer != null) {
            producer.flush();
            producer.close();
        }
    }
}

package com.ruoyi.base.flink.sink;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.model.TrailVersion;
import com.ruoyi.base.flink.util.TrailJsonCodec;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;

import java.util.Properties;

/** 轨迹版本事件下游 Kafka Sink，至少一次语义。 */
@Slf4j
public class TrailKafkaSink extends RichSinkFunction<TrailVersion> {

    private static final long serialVersionUID = 1L;

    private final TrailJobConfig config;
    private final String topic;
    private transient KafkaProducer<String, String> producer;

    public TrailKafkaSink(TrailJobConfig config, String topic) {
        this.config = config;
        this.topic = topic;
    }

    @Override
    public void open(Configuration parameters) {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, config.getKafkaBootstrapServers());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, "true");
        props.put(ProducerConfig.RETRIES_CONFIG, "5");
        props.put(ProducerConfig.COMPRESSION_TYPE_CONFIG, "lz4");
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        producer = new KafkaProducer<>(props);
    }

    @Override
    public void invoke(TrailVersion version, Context context) {
        if (version == null || topic == null || topic.trim().isEmpty()) {
            return;
        }
        try {
            producer.send(new ProducerRecord<>(topic, version.getPlateKey(),
                    TrailJsonCodec.versionEventJson(version)));
        } catch (Exception e) {
            log.error("[Kafka Sink] 发送版本事件失败 trajectory={}", version.getTrajectoryId(), e);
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

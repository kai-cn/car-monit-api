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
import java.util.concurrent.TimeUnit;

/**
 * 轨迹版本事件 Sink（可选）：写 {@code trail-version-events}。
 *
 * <p>供 ES 同步/补算、逃费分析等下游按版本消费；与 GaussDB 写入解耦。
 * 未配置 Topic 时自动跳过。</p>
 */
@Slf4j
public class KafkaTrailVersionSink extends RichSinkFunction<TrailVersion> {

    private static final long serialVersionUID = 1L;

    private final TrailJobConfig config;
    private transient KafkaProducer<String, String> producer;

    public KafkaTrailVersionSink(TrailJobConfig config) {
        this.config = config;
    }

    @Override
    public void open(Configuration parameters) {
        if (config.getTrailVersionTopic() == null || config.getTrailVersionTopic().trim().isEmpty()) {
            log.info("[版本事件 Sink] 未配置 Topic，跳过");
            return;
        }
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, config.getKafkaBootstrapServers());
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.RETRIES_CONFIG, Integer.MAX_VALUE);
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, true);
        props.put(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION, 5);
        if (config.getKafkaSecurityProtocol() != null && !config.getKafkaSecurityProtocol().isEmpty()) {
            props.put("security.protocol", config.getKafkaSecurityProtocol());
        }
        if (config.getKafkaSaslMechanism() != null && !config.getKafkaSaslMechanism().isEmpty()) {
            props.put("sasl.mechanism", config.getKafkaSaslMechanism());
        }
        if (config.getKafkaSaslJaasConfig() != null && !config.getKafkaSaslJaasConfig().isEmpty()) {
            props.put("sasl.jaas.config", config.getKafkaSaslJaasConfig());
        }
        producer = new KafkaProducer<>(props);
        log.info("[版本事件 Sink] 已启动 topic={}", config.getTrailVersionTopic());
    }

    @Override
    public void invoke(TrailVersion version, Context context) throws Exception {
        if (producer == null || version == null) {
            return;
        }
        producer.send(new ProducerRecord<>(config.getTrailVersionTopic(),
                version.getTrajectoryId(), TrailJsonCodec.versionEventJson(version)))
                .get(10, TimeUnit.SECONDS);
    }

    @Override
    public void close() {
        if (producer != null) {
            try {
                producer.flush();
            } finally {
                producer.close();
            }
        }
    }
}

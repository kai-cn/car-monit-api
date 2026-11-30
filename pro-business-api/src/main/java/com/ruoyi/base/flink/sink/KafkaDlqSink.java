package com.ruoyi.base.flink.sink;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.model.DlqRecord;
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
 * DLQ Sink：按错误类型路由到 parse/invalid/conflict/overflow/late 五个 Topic。
 *
 * <p>写入失败会抛异常使作业失败，避免“DLQ 没写成功但 offset 已提交”造成数据丢失。</p>
 */
@Slf4j
public class KafkaDlqSink extends RichSinkFunction<DlqRecord> {

    private static final long serialVersionUID = 1L;

    private final TrailJobConfig config;
    private transient KafkaProducer<String, String> producer;

    public KafkaDlqSink(TrailJobConfig config) {
        this.config = config;
    }

    @Override
    public void open(Configuration parameters) {
        if (!config.isDlqEnabled()) {
            log.info("[DLQ Sink] 已禁用");
            return;
        }
        producer = new KafkaProducer<>(producerProps());
        log.info("[DLQ Sink] 已启动: parse={}, invalid={}, conflict={}, overflow={}, late={}",
                config.getDlqParseTopic(), config.getDlqInvalidTopic(), config.getDlqConflictTopic(),
                config.getDlqOverflowTopic(), config.getDlqLateTopic());
    }

    @Override
    public void invoke(DlqRecord record, Context context) throws Exception {
        if (producer == null || record == null) {
            return;
        }
        String topic = record.targetTopic(config.getDlqParseTopic(), config.getDlqInvalidTopic(),
                config.getDlqConflictTopic(), config.getDlqOverflowTopic(), config.getDlqLateTopic());
        if (topic == null || topic.trim().isEmpty()) {
            log.warn("[DLQ Sink] 未配置目标 Topic，丢弃 {}: {}", record.getErrorType(), record.getErrorReason());
            return;
        }
        String key = record.getEventId() != null ? record.getEventId() : record.getPlateKey();
        producer.send(new ProducerRecord<>(topic, key, TrailJsonCodec.dlqJson(record)))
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

    private Properties producerProps() {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, config.getKafkaBootstrapServers());
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.RETRIES_CONFIG, Integer.MAX_VALUE);
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, true);
        props.put(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION, 5);
        props.put(ProducerConfig.LINGER_MS_CONFIG, 10);
        applySecurity(props);
        return props;
    }

    private void applySecurity(Properties props) {
        if (config.getKafkaSecurityProtocol() != null && !config.getKafkaSecurityProtocol().isEmpty()) {
            props.put("security.protocol", config.getKafkaSecurityProtocol());
        }
        if (config.getKafkaSaslMechanism() != null && !config.getKafkaSaslMechanism().isEmpty()) {
            props.put("sasl.mechanism", config.getKafkaSaslMechanism());
        }
        if (config.getKafkaSaslJaasConfig() != null && !config.getKafkaSaslJaasConfig().isEmpty()) {
            props.put("sasl.jaas.config", config.getKafkaSaslJaasConfig());
        }
    }
}

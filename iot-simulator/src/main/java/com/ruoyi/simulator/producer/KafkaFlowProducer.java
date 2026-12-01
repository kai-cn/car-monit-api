package com.ruoyi.simulator.producer;

import com.ruoyi.simulator.generator.SimulatedEvent;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.List;
import java.util.Properties;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Kafka 生产端：acks=all + 幂等 + lz4，key=plate 保证同一车牌有序。
 * 支持限速（events/s）与按比例重复发送。
 */
public class KafkaFlowProducer implements AutoCloseable {

    private static final Logger LOG = LoggerFactory.getLogger(KafkaFlowProducer.class);

    private final KafkaProducer<String, String> producer;
    private final String topic;

    public KafkaFlowProducer(String bootstrapServers, String topic) {
        if (bootstrapServers == null || bootstrapServers.trim().isEmpty()) {
            throw new IllegalArgumentException("bootstrapServers 不能为空");
        }
        if (topic == null || topic.trim().isEmpty()) {
            throw new IllegalArgumentException("topic 不能为空");
        }
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrapServers);
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, "true");
        props.put(ProducerConfig.COMPRESSION_TYPE_CONFIG, "lz4");
        props.put(ProducerConfig.RETRIES_CONFIG, Integer.MAX_VALUE);
        props.put(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION, 5);
        props.put(ProducerConfig.LINGER_MS_CONFIG, 5);
        props.put(ProducerConfig.CLIENT_ID_CONFIG, "iot-simulator");
        this.producer = new KafkaProducer<>(props);
        this.topic = topic;
    }

    /**
     * 发送事件。
     *
     * @param events         事件列表
     * @param ratePerSecond  每秒事件数，0 表示不限速
     * @param duplicateRatio 重复发送比例 [0,1]
     * @return 实际发送条数
     */
    public long produce(List<SimulatedEvent> events, double ratePerSecond, double duplicateRatio) {
        if (events == null || events.isEmpty()) {
            return 0L;
        }
        long intervalNanos = ratePerSecond > 0 ? (long) (1_000_000_000L / ratePerSecond) : 0L;
        long nextSendNanos = System.nanoTime();
        double ratio = Math.max(0.0, Math.min(1.0, duplicateRatio));
        AtomicLong sent = new AtomicLong();

        for (SimulatedEvent event : events) {
            long now = System.nanoTime();
            if (intervalNanos > 0 && nextSendNanos > now) {
                long waitNanos = nextSendNanos - now;
                try {
                    Thread.sleep(waitNanos / 1_000_000L, (int) (waitNanos % 1_000_000L));
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                    break;
                }
            }
            send(event, sent);
            if (ratio > 0 && Math.random() < ratio) {
                send(event, sent);
            }
            nextSendNanos += intervalNanos;
        }
        producer.flush();
        return sent.get();
    }

    private void send(SimulatedEvent event, AtomicLong sent) {
        ProducerRecord<String, String> record =
                new ProducerRecord<>(topic, event.getPlate(), event.getJson());
        producer.send(record, (metadata, exception) -> {
            if (exception != null) {
                LOG.error("[Kafka] 发送失败 plate={}, state={}", event.getPlate(), event.getStateType(), exception);
            }
        });
        sent.incrementAndGet();
    }

    @Override
    public void close() {
        try {
            producer.flush();
        } finally {
            producer.close();
        }
    }
}

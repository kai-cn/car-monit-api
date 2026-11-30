package com.ruoyi.simulator.producer;

import com.ruoyi.simulator.generator.SimulatedEvent;
import com.ruoyi.simulator.generator.SimulatedJourney;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;

import java.util.List;
import java.util.Properties;
import java.util.Random;
import java.util.concurrent.atomic.AtomicReference;

/**
 * 高可靠 Kafka 生产者：车牌为 key、acks=all、幂等、LZ4 压缩。
 *
 * <p>支持限速、重复消息注入（验证 Flink 去重）与失败快速退出。</p>
 */
public class KafkaFlowProducer implements AutoCloseable {

    private final KafkaProducer<String, String> producer;
    private final String topic;
    private final double duplicateRatio;
    private final long rate;
    private final Random random;
    private final AtomicReference<Exception> asyncError = new AtomicReference<>();

    public KafkaFlowProducer(String bootstrapServers, String topic, long rate,
                             double duplicateRatio, long seed) {
        this.topic = topic;
        this.rate = rate;
        this.duplicateRatio = duplicateRatio;
        this.random = new Random(seed);
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrapServers);
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, true);
        props.put(ProducerConfig.RETRIES_CONFIG, Integer.MAX_VALUE);
        props.put(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION, 5);
        props.put(ProducerConfig.COMPRESSION_TYPE_CONFIG, "lz4");
        props.put(ProducerConfig.LINGER_MS_CONFIG, 5);
        props.put(ProducerConfig.BATCH_SIZE_CONFIG, 32768);
        this.producer = new KafkaProducer<>(props);
    }

    /**
     * 发送全部行程，返回发送事件数。
     */
    public long send(List<SimulatedJourney> journeys) throws Exception {
        long start = System.currentTimeMillis();
        long sent = 0;
        for (SimulatedJourney journey : journeys) {
            List<SimulatedEvent> events = journey.getEvents();
            for (int i = 0; i < events.size(); i++) {
                throttle(start, sent);
                sendOne(journey.getPlate(), events.get(i).getJson());
                sent++;
                if (duplicateRatio > 0 && random.nextDouble() < duplicateRatio && i > 0) {
                    // 原样重发上一条，验证 pointUuid 幂等去重
                    sendOne(journey.getPlate(), events.get(i - 1).getJson());
                }
            }
            if (sent % 2000 < events.size()) {
                System.out.println("  已发送 " + sent + " 条, 用时 "
                        + (System.currentTimeMillis() - start) + "ms");
            }
        }
        producer.flush();
        if (asyncError.get() != null) {
            throw new IllegalStateException("Kafka 异步发送失败", asyncError.get());
        }
        long elapsed = Math.max(1L, System.currentTimeMillis() - start);
        System.out.println("发送完成: journeys=" + journeys.size() + ", events=" + sent
                + ", elapsed=" + elapsed + "ms, rate=" + (sent * 1000L / elapsed) + " events/s");
        return sent;
    }

    private void sendOne(String key, String value) {
        producer.send(new ProducerRecord<>(topic, key, value), (metadata, exception) -> {
            if (exception != null) {
                asyncError.compareAndSet(null, exception);
            }
        });
    }

    private void throttle(long startMillis, long sent) {
        if (rate <= 0) {
            return;
        }
        long target = startMillis + sent * 1000L / rate;
        long now = System.currentTimeMillis();
        if (target > now) {
            try {
                Thread.sleep(target - now);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }
    }

    @Override
    public void close() {
        producer.close();
    }
}

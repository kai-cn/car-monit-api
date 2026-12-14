/*
 * @description Kafka 写入端。负责把契约信封与 DLQ 记录发到 Kafka，
 *              并把「是否写成功」如实回传给 AMQP 消费端决定是否 ack。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import com.ruoyi.flink.common.util.Json;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.clients.producer.RecordMetadata;
import org.apache.kafka.common.serialization.StringSerializer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Properties;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Kafka 写入端。
 *
 * <p>配置与 {@code UnifiedProducer} 对齐（acks=all + 幂等 + lz4），保证真实数据与造数数据
 * 在同一个 topic 里具备相同的投递语义。</p>
 *
 * <p><b>同步发送而非异步</b>：桥接的吞吐量由 AMQP 拉取节奏决定（免费单元本来就有限速），
 * 不构成瓶颈；而异步发送会让「写成功」与「ack 消息」之间产生窗口，进程崩溃时可能丢数。
 * 这里选择「发送 → 等确认 → 再 ack」，用一点延迟换不丢数据。</p>
 */
public final class KafkaSink implements EnvelopeSink {

    private static final Logger LOG = LoggerFactory.getLogger(KafkaSink.class);

    /** 单条发送的等待上限。超时视为失败，消息不 ack，由 IoTDA 重投。 */
    private static final long SEND_TIMEOUT_SECONDS = 15L;

    private final KafkaProducer<String, String> producer;
    private final String topic;
    private final String dlqTopic;
    private final AtomicLong sent = new AtomicLong();
    private final AtomicLong failed = new AtomicLong();
    private final AtomicLong deadLettered = new AtomicLong();

    public KafkaSink(String bootstrapServers, String topic, String dlqTopic) {
        this.topic = topic;
        this.dlqTopic = dlqTopic;
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrapServers);
        props.put(ProducerConfig.CLIENT_ID_CONFIG, "iotda-bridge");
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, "true");
        props.put(ProducerConfig.RETRIES_CONFIG, String.valueOf(Integer.MAX_VALUE));
        props.put(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION, "5");
        props.put(ProducerConfig.LINGER_MS_CONFIG, "5");
        props.put(ProducerConfig.BATCH_SIZE_CONFIG, "65536");
        props.put(ProducerConfig.COMPRESSION_TYPE_CONFIG, "lz4");
        props.put(ProducerConfig.BUFFER_MEMORY_CONFIG, String.valueOf(64 * 1024 * 1024));
        this.producer = new KafkaProducer<>(props);
    }

    /**
     * 发送一条契约信封。
     *
     * @param envelope 信封（由 {@link EnvelopeMapper} 产出）
     * @return true 表示已确认写入；false 表示失败（调用方不应 ack）
     */
    @Override
    public boolean send(Map<String, Object> envelope) {
        // key 用 plateGroupKey 保证同一车牌有序；无牌车用 sourceKey 兜底，
        // 不能用 null——null key 会轮询分区，同一辆车的轨迹被打散到不同分区
        Object keyObj = envelope.get("plateGroupKey");
        if (keyObj == null) {
            keyObj = envelope.get("sourceKey");
        }
        String key = keyObj == null ? null : String.valueOf(keyObj);
        String value = Json.write(envelope);

        Future<RecordMetadata> future =
                producer.send(new ProducerRecord<String, String>(topic, key, value));
        try {
            RecordMetadata meta = future.get(SEND_TIMEOUT_SECONDS, TimeUnit.SECONDS);
            sent.incrementAndGet();
            LOG.debug("已写入 {} partition={} offset={} key={}",
                    topic, meta.partition(), meta.offset(), key);
            return true;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            failed.incrementAndGet();
            LOG.error("发送被中断，消息未确认: key={}", key, e);
            return false;
        } catch (ExecutionException | TimeoutException e) {
            failed.incrementAndGet();
            LOG.error("发送失败，消息未确认: key={} cause={}", key, e.toString());
            return false;
        }
    }

    /**
     * 把无法映射的原始消息写入 DLQ。
     *
     * <p>DLQ 本身写失败只记日志、不阻断主流程——否则一条毒消息会让整个消费停摆。
     * 但必须留下完整现场（原始报文 + 失败原因），否则事后无法复现。</p>
     *
     * @param rawBody    原始消息体
     * @param reasonCode 失败分类码
     * @param detail     详细原因
     */
    @Override
    public void deadLetter(String rawBody, String reasonCode, String detail) {
        Map<String, Object> record = new LinkedHashMap<>();
        record.put("schemaVersion", 1);
        record.put("stage", "iotda-bridge");
        record.put("reasonCode", reasonCode);
        record.put("detail", detail);
        record.put("receivedAt", Instant.now().toString());
        record.put("rawBody", rawBody);
        try {
            producer.send(new ProducerRecord<String, String>(dlqTopic, reasonCode, Json.write(record)))
                    .get(SEND_TIMEOUT_SECONDS, TimeUnit.SECONDS);
            deadLettered.incrementAndGet();
            LOG.warn("已写入 DLQ: reason={} detail={}", reasonCode, detail);
        } catch (Exception e) {
            // 兜底：连 DLQ 都写不进去时，至少把原文打进日志，别让数据凭空消失
            LOG.error("DLQ 写入失败，原文如下: reason={} body={}", reasonCode, rawBody, e);
        }
    }

    @Override
    public void flush() {
        producer.flush();
    }

    @Override
    public long sentCount() {
        return sent.get();
    }

    @Override
    public long failedCount() {
        return failed.get();
    }

    @Override
    public long deadLetteredCount() {
        return deadLettered.get();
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

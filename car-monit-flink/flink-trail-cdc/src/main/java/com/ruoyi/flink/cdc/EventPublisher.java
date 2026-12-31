/*
 * @description Kafka 事件发布：按逻辑表路由到 flow/fee/trail 三个 topic，key=table:pk 保证同文档有序。
 *              发送同步等待 ack（最多 15s），失败抛异常让采集停止，不允许静默丢事件。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.cdc;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.Closeable;
import java.util.Properties;
import java.util.concurrent.TimeUnit;

/**
 * 事件发布器。
 */
public final class EventPublisher implements Closeable {

    private static final Logger LOG = LoggerFactory.getLogger(EventPublisher.class);

    private final KafkaProducer<String, String> producer;
    private final String flowTopic;
    private final String feeTopic;
    private final String trailTopic;
    private final String dlqTopic;

    public EventPublisher(String bootstrapServers, String flowTopic, String feeTopic, String trailTopic,
                          String dlqTopic) {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrapServers);
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, "true");
        props.put(ProducerConfig.RETRIES_CONFIG, Integer.MAX_VALUE);
        props.put(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION, 5);
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.LINGER_MS_CONFIG, 20);
        props.put(ProducerConfig.BATCH_SIZE_CONFIG, 65536);
        this.producer = new KafkaProducer<String, String>(props);
        this.flowTopic = flowTopic;
        this.feeTopic = feeTopic;
        this.trailTopic = trailTopic;
        this.dlqTopic = dlqTopic;
    }

    private final java.util.concurrent.atomic.AtomicReference<Exception> asyncError =
            new java.util.concurrent.atomic.AtomicReference<Exception>();

    public void publish(ChangeEvent event) throws Exception {
        Exception prev = asyncError.get();
        if (prev != null) {
            throw new IllegalStateException("Kafka 异步发送已有失败: " + prev.getMessage(), prev);
        }
        String topic = topicOf(event.getTable());
        String key = event.getTable() + ":" + event.getPrimaryKey();
        // 异步批量发送：不要逐条 .get()（否则 linger/batch 失效，吞吐被 RTT 压死在 ~100 条/s）。
        // 位点/事务提交前由调用方显式 flush() 确认本批全部 ACK。
        producer.send(new ProducerRecord<String, String>(topic, key, Json.write(event)), (meta, err) -> {
            if (err != null) {
                asyncError.compareAndSet(null, new Exception(err));
            }
        });
    }

    /** 刷新并确认当前已提交给 producer 的消息全部成功写入 Kafka；任一失败抛异常。 */
    public void flush() throws Exception {
        producer.flush();
        Exception err = asyncError.get();
        if (err != null) {
            throw new IllegalStateException("Kafka 异步发送失败: " + err.getMessage(), err);
        }
    }

    /** 毒丸事件：同步写 DLQ，成功后继续；失败抛异常让采集停止。 */
    public void publishDlq(String raw, String errorType, String errorReason) throws Exception {
        java.util.Map<String, Object> dlq = new java.util.LinkedHashMap<String, Object>();
        dlq.put("raw", raw);
        dlq.put("errorType", errorType);
        dlq.put("errorReason", errorReason);
        dlq.put("failedAt", java.time.Instant.now().toString());
        producer.send(new ProducerRecord<String, String>(dlqTopic, Json.write(dlq))).get(15, TimeUnit.SECONDS);
    }

    private String topicOf(String logicalTable) {
        TableSpec spec = SearchTables.byLogical(logicalTable);
        if (spec == null) {
            throw new IllegalArgumentException("未注册的逻辑表: " + logicalTable);
        }
        if ("trail-fitting-v2".equals(spec.indexPrefix())) {
            return trailTopic;
        }
        if ("fee-records-v2".equals(spec.indexPrefix())) {
            return feeTopic;
        }
        return flowTopic;
    }

    @Override
    public void close() {
        try {
            producer.flush();
            producer.close(java.time.Duration.ofSeconds(10));
        } catch (Exception e) {
            LOG.warn("关闭 producer 失败: {}", e.getMessage());
        }
    }
}

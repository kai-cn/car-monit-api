/*
 * @description DLQ 发布器：拒绝记录落 Kafka DLQ topic，而不是只写日志/指标（BUG-06 收尾项）。
 *              供两处复用：KafkaDlqSink（解析侧 side-output 流）与 JDBC sink（入库侧隔离）。
 *              发送语义与 KafkaDlqSink 原实现一致：同步发送 + 30s 超时，失败即抛——
 *              DLQ 写不进去宁可作业失败，也绝不能静默丢失拒绝记录（否则等于把毒丸放行且无痕）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.util.Json;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;

import java.util.Properties;
import java.util.concurrent.TimeUnit;

/**
 * 可内嵌在任意 RichSinkFunction 里的 DLQ 生产者。
 */
public class DlqPublisher {

    private final String bootstrapServers;
    private final String topic;
    private final String clientId;
    private transient KafkaProducer<String, String> producer;

    public DlqPublisher(String bootstrapServers, String topic, String clientId) {
        this.bootstrapServers = bootstrapServers;
        this.topic = topic;
        this.clientId = clientId;
    }

    /** 创建底层生产者；幂等 + 无限重试，保证拒绝记录至少到达一次。 */
    public void open() {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrapServers);
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, "true");
        props.put(ProducerConfig.RETRIES_CONFIG, String.valueOf(Integer.MAX_VALUE));
        props.put(ProducerConfig.LINGER_MS_CONFIG, "0");
        props.put(ProducerConfig.CLIENT_ID_CONFIG, clientId);
        producer = new KafkaProducer<String, String>(props);
    }

    /** 同步发布一条死信；任何失败都抛出，由上层作业失败机制兜底。 */
    public void publish(DlqRecord record) {
        if (producer == null) {
            throw new IllegalStateException("DlqPublisher 未初始化（漏调 open）");
        }
        String key = record.getEventId() == null
                ? String.valueOf(record.getKafkaOffset()) : record.getEventId();
        try {
            producer.send(new ProducerRecord<String, String>(topic, key, Json.write(record)))
                    .get(30, TimeUnit.SECONDS);
        } catch (Exception e) {
            throw new IllegalStateException("DLQ 写入失败，作业将失败以触发 checkpoint 回放", e);
        }
    }

    public void close() {
        if (producer != null) {
            producer.flush();
            producer.close();
            producer = null;
        }
    }
}

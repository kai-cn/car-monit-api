/*
 * @description 统一 Kafka 生产者。所有来源的流水都封装成同一信封发往 device-raw-data，
 *              由 Flink 单一入口消费——这与「每张表一个 topic」相比，避免了多 topic 水位不一致、
 *              跨源乱序无法统一处理的问题。生产端开启幂等与 acks=all，保证模拟压测时数据不丢。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator;

import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Json;
import com.ruoyi.flink.simulator.gen.SimEvent;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;

import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Properties;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 统一流水生产者。
 */
public class UnifiedProducer implements AutoCloseable {

    private final KafkaProducer<String, String> producer;
    private final String topic;
    private final AtomicLong sent = new AtomicLong();
    private final AtomicLong failed = new AtomicLong();
    private final AtomicLong duplicated = new AtomicLong();

    public UnifiedProducer(String bootstrapServers, String topic, String clientId) {
        this.topic = topic;
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrapServers);
        props.put(ProducerConfig.CLIENT_ID_CONFIG, clientId);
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
        this.producer = new KafkaProducer<String, String>(props);
    }

    /**
     * 发送单条事件。
     *
     * @param event     事件
     * @param duplicate 是否重复投递（验证去重）
     */
    public void send(SimEvent event, boolean duplicate) {
        String payload = toEnvelopeJson(event);
        String key = event.getPlateKey() == null ? event.getPointUuid() : event.getPlateKey();
        producer.send(new ProducerRecord<String, String>(topic, key, payload), (metadata, exception) -> {
            if (exception == null) {
                sent.incrementAndGet();
            } else {
                failed.incrementAndGet();
            }
        });
        if (duplicate) {
            // 同 eventId/pointUuid 再投一次：Flink 侧必须按 pointUuid 去重，不能重复累加点数
            producer.send(new ProducerRecord<String, String>(topic, key, payload), (metadata, exception) -> {
                if (exception == null) {
                    duplicated.incrementAndGet();
                }
            });
        }
    }

    /** 序列化为标准信封 JSON。 */
    public static String toEnvelopeJson(SimEvent event) {
        Map<String, Object> envelope = new LinkedHashMap<String, Object>();
        // 契约 E006：信封 sourceKey 必须等于附录 D 注册表 primaryKey 从 payload 推导的值；
        // 注意它与轨迹业务键（SimEvent.sourceKey=cid/datauuid）是两个概念，不能混用。
        String contractKey = contractSourceKey(event);
        envelope.put("schemaVersion", 1);
        envelope.put("eventId", "IOTDA:" + event.getStateType().code() + ":" + contractKey);
        envelope.put("pointUuid", event.getPointUuid());
        envelope.put("stateType", event.getStateType().code());
        // 契约信封必填：sourceEventType 与 StateType.code() 一一对应（附录 D 注册表）
        envelope.put("sourceEventType", event.getStateType().code());
        // 模拟器只产生新增流水；去重与迟到由 dup-rate / late-rate 表达
        envelope.put("operation", "INSERT");
        // 无 sourceVersion（模拟数据不带源端版本号），按契约要求标记未知质量
        envelope.put("versionQuality", "SOURCE_VERSION_UNKNOWN");
        envelope.put("sourceSystem", "HUAWEI_IOTDA");
        Object deviceId = event.getPayload().get("deviceid");
        if (deviceId == null) {
            deviceId = event.getPayload().get("deviceip");
        }
        if (deviceId == null) {
            deviceId = event.getPayload().get("devicecode");
        }
        envelope.put("deviceId", deviceId);
        envelope.put("eventTime", TimeSupport.formatPointTime(event.getCaptureTime()));
        envelope.put("ingestTime", TimeSupport.formatPointTime(
                event.getIngestTime() == null ? Instant.now() : event.getIngestTime()));
        envelope.put("plateRaw", event.getPlateRaw());
        envelope.put("locationCode", event.getLocationCode());
        if (event.getDirection() != null) {
            envelope.put("direction", event.getDirection());
        }
        envelope.put("sourceKey", contractKey);
        envelope.put("payload", event.getPayload());
        return Json.write(envelope);
    }

    /** 按附录 D《来源注册表》primaryKey.columns 推导信封 sourceKey（encoding=raw，单列表直接取值）。 */
    private static String contractSourceKey(SimEvent event) {
        Map<String, Object> p = event.getPayload();
        Object v;
        switch (event.getStateType()) {
            case FEE_STATION_ENTER:
            case FEE_STATION_EXIT:
                v = p.get("id");
                break;
            case BORDER_WEIGHING:
            case SERVICE_AREA_CAPTURE:
                v = p.get("datauuid");
                break;
            default:
                // GantryCapture / StationCapture / ProvCapture / FeeRecord 主键均为 big_id（字符串写入）
                v = p.get("big_id");
                break;
        }
        return v == null ? event.getSourceKey() : String.valueOf(v);
    }

    public void flush() {
        producer.flush();
    }

    public long sentCount() {
        return sent.get();
    }

    public long failedCount() {
        return failed.get();
    }

    public long duplicatedCount() {
        return duplicated.get();
    }

    @Override
    public void close() {
        producer.flush();
        producer.close();
    }
}

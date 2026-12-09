/*
 * @description 事件解析与校验：不合法事件同步写 DLQ（send().get()），绝不静默 filter。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.sync;

import org.apache.flink.api.common.functions.OpenContext;
import com.ruoyi.flink.common.cdc.ChangeEvent;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.streaming.api.functions.ProcessFunction;
import org.apache.flink.util.Collector;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Properties;
import java.util.concurrent.TimeUnit;

/**
 * 解析/校验函数。
 */
public final class EventParseFunction extends ProcessFunction<String, ChangeEvent> {

    private static final Logger LOG = LoggerFactory.getLogger(EventParseFunction.class);

    private final String bootstrap;
    private final String dlqTopic;
    private transient KafkaProducer<String, String> dlq;

    public EventParseFunction(String bootstrap, String dlqTopic) {
        this.bootstrap = bootstrap;
        this.dlqTopic = dlqTopic;
    }

    @Override
    public void open(OpenContext parameters) {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap);
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        dlq = new KafkaProducer<String, String>(props);
    }

    @Override
    public void processElement(String value, Context ctx, Collector<ChangeEvent> out) {
        ChangeEvent event;
        try {
            event = Json.read(value, ChangeEvent.class);
        } catch (Exception e) {
            toDlq(value, "parse_error", e.getMessage());
            return;
        }
        Invalid invalid = validate(event);
        if (invalid != null) {
            // 用 errorType 区分「JSON 都解析不了」和「字段不合契约」，运维看 DLQ 就能判断是生产端还是消费端问题
            toDlq(value, invalid.type, invalid.reason);
            return;
        }
        out.collect(event);
    }

    private Invalid validate(ChangeEvent event) {
        if (event == null) {
            return new Invalid("invalid_event", "null event");
        }
        if (event.getSchemaVersion() != 2) {
            return new Invalid("invalid_event", "unsupported schemaVersion=" + event.getSchemaVersion());
        }
        if (SearchTables.byLogical(event.getTable()) == null) {
            return new Invalid("invalid_event", "unknown table=" + event.getTable());
        }
        String op = event.getOperation();
        if (!"INSERT".equals(op) && !"UPDATE".equals(op) && !"DELETE".equals(op)) {
            return new Invalid("invalid_event", "bad operation=" + op);
        }
        if (event.getPrimaryKey() == null || event.getPrimaryKey().isEmpty()) {
            return new Invalid("invalid_event", "missing primaryKey");
        }
        // sourceSeq 直接当 ES 的 version 用（external_gte）。字段缺失时 Jackson 会留 0，
        // 而 version=0 的写入在 external_gte 下「永远不冲突」，等于绕过了乱序保护；
        // 反过来若沿用 v1 outbox 的裸 id，又会与 epoch 化后的新 seq 撞在同一个版本空间里。
        // 这里在解析阶段就拦掉，避免坏事件一路走到 EsBulkSink 才被逐条 DLQ。
        if (event.getSourceSeq() <= 0) {
            return new Invalid("bad_source_seq",
                    "bad sourceSeq=" + event.getSourceSeq() + "（生产端未设置版本号）");
        }
        if (event.getEventTimeMillis() <= 0) {
            return new Invalid("invalid_event", "bad eventTimeMillis");
        }
        if (!"DELETE".equals(op) && (event.getPayload() == null || event.getPayload().isEmpty())) {
            return new Invalid("invalid_event", "missing payload");
        }
        return null;
    }

    /** 校验失败结果：类型用于 DLQ 分流，原因用于排障。 */
    private static final class Invalid {
        private final String type;
        private final String reason;

        private Invalid(String type, String reason) {
            this.type = type;
            this.reason = reason;
        }
    }

    private void toDlq(String raw, String type, String reason) {
        try {
            Map<String, Object> body = new LinkedHashMap<String, Object>();
            body.put("raw", raw);
            body.put("errorType", type);
            body.put("errorReason", reason);
            body.put("failedAt", java.time.Instant.now().toString());
            dlq.send(new ProducerRecord<String, String>(dlqTopic, Json.write(body))).get(10, TimeUnit.SECONDS);
            LOG.warn("事件进 DLQ: {} - {}", type, reason);
        } catch (Exception e) {
            throw new IllegalStateException("DLQ 写入失败，停止作业", e);
        }
    }

    @Override
    public void close() {
        if (dlq != null) {
            dlq.flush();
            dlq.close(java.time.Duration.ofSeconds(5));
        }
    }
}

/*
 * @description 事件解析与校验：不合法事件同步写 DLQ（send().get()），绝不静默 filter。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.sync;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.configuration.Configuration;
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
    public void open(Configuration parameters) {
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
        String invalid = validate(event);
        if (invalid != null) {
            toDlq(value, "invalid_event", invalid);
            return;
        }
        out.collect(event);
    }

    private String validate(ChangeEvent event) {
        if (event == null) {
            return "null event";
        }
        if (event.getSchemaVersion() != 2) {
            return "unsupported schemaVersion=" + event.getSchemaVersion();
        }
        if (SearchTables.byLogical(event.getTable()) == null) {
            return "unknown table=" + event.getTable();
        }
        String op = event.getOperation();
        if (!"INSERT".equals(op) && !"UPDATE".equals(op) && !"DELETE".equals(op)) {
            return "bad operation=" + op;
        }
        if (event.getPrimaryKey() == null || event.getPrimaryKey().isEmpty()) {
            return "missing primaryKey";
        }
        if (event.getEventTimeMillis() <= 0) {
            return "bad eventTimeMillis";
        }
        if (!"DELETE".equals(op) && (event.getPayload() == null || event.getPayload().isEmpty())) {
            return "missing payload";
        }
        return null;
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

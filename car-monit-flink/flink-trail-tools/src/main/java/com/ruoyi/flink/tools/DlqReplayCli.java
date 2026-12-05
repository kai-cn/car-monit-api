/*
 * @description DLQ 重放：把 search-sync-v2-dlq 里的死信按「原表」重新投回对应的 v2 topic。
 *
 *              为什么必须有这个子命令：DLQ 只写不消费，Kafka 保留 7 天后消息物理消失，
 *              等于「写进 DLQ」最终就是「永久丢失」。而 400/403 这类永久错误（strict mapping
 *              类型不符）恰恰只能靠人工修数据后重放，没有重放通道就没有补救手段。
 *
 *              重放是安全的：消费端用 sourceSeq 作外部版本 + external_gte，
 *              重复重放同一条事件只会 409 收敛，不会产生重复文档。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.util.Json;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.clients.consumer.ConsumerRecords;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringDeserializer;
import org.apache.kafka.common.serialization.StringSerializer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import java.util.concurrent.TimeUnit;

/**
 * dlq-replay 子命令。
 */
public final class DlqReplayCli {

    private static final Logger LOG = LoggerFactory.getLogger(DlqReplayCli.class);

    /** DLQ 里带 event 的死信可以直接重投；带 raw 的是解析阶段就失败的，需要人工判断。 */
    private static final Map<String, String> TABLE_TOPIC = new LinkedHashMap<String, String>();

    static {
        TABLE_TOPIC.put("snapshot", "search-sync-v2-flow");
        TABLE_TOPIC.put("prov", "search-sync-v2-flow");
        TABLE_TOPIC.put("station", "search-sync-v2-flow");
        TABLE_TOPIC.put("weight", "search-sync-v2-flow");
        TABLE_TOPIC.put("service", "search-sync-v2-flow");
        TABLE_TOPIC.put("fee", "search-sync-v2-fee");
        // 入口/出口流水同样是 fee 索引的源（SearchTables 里是独立逻辑表），
        // 漏登记会让它们的 event 型死信被当成「不可路由」永久跳过（复审 I-3）。
        TABLE_TOPIC.put("fee_enter", "search-sync-v2-fee");
        TABLE_TOPIC.put("fee_exit", "search-sync-v2-fee");
        TABLE_TOPIC.put("trail", "search-sync-v2-trail");
    }

    private DlqReplayCli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        String bootstrap = opts.getOrDefault("bootstrap-servers", "127.0.0.1:9092");
        String dlq = opts.getOrDefault("dlq-topic", "search-sync-v2-dlq");
        boolean dryRun = Boolean.parseBoolean(opts.getOrDefault("dry-run", "false"));
        int limit = Integer.parseInt(opts.getOrDefault("limit", "0"));
        String onlyType = opts.get("error-type");

        Properties consumerProps = new Properties();
        consumerProps.put(ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap);
        consumerProps.put(ConsumerConfig.GROUP_ID_CONFIG, "dlq-replay-" + System.currentTimeMillis());
        consumerProps.put(ConsumerConfig.KEY_DESERIALIZER_CLASS_CONFIG, StringDeserializer.class.getName());
        consumerProps.put(ConsumerConfig.VALUE_DESERIALIZER_CLASS_CONFIG, StringDeserializer.class.getName());
        consumerProps.put(ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, "earliest");
        consumerProps.put(ConsumerConfig.ENABLE_AUTO_COMMIT_CONFIG, "false");

        Properties producerProps = new Properties();
        producerProps.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap);
        producerProps.put(ProducerConfig.ACKS_CONFIG, "all");
        producerProps.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        producerProps.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());

        int scanned = 0;
        int replayed = 0;
        int skipped = 0;
        Map<String, Integer> byTopic = new LinkedHashMap<String, Integer>();

        try (KafkaConsumer<String, String> consumer = new KafkaConsumer<String, String>(consumerProps);
             KafkaProducer<String, String> producer = new KafkaProducer<String, String>(producerProps)) {

            consumer.subscribe(Collections.singletonList(dlq));
            long deadline = System.currentTimeMillis() + 15000L;
            while (System.currentTimeMillis() < deadline) {
                ConsumerRecords<String, String> records = consumer.poll(Duration.ofSeconds(2));
                if (records.isEmpty()) {
                    // 空轮询两次就认为读到末尾（DLQ 量通常不大）
                    if (System.currentTimeMillis() > deadline - 11000L) {
                        break;
                    }
                    continue;
                }
                for (ConsumerRecord<String, String> record : records) {
                    scanned++;
                    if (limit > 0 && scanned > limit) {
                        break;
                    }
                    String body = record.value();
                    String errorType = null;
                    String targetTopic = null;
                    String payload = null;
                    String eventKey = null;
                    try {
                        Map<String, Object> map = Json.read(body, Map.class);
                        errorType = map.get("errorType") == null ? null : String.valueOf(map.get("errorType"));
                        Object event = map.get("event");
                        if (event instanceof Map) {
                            Object table = ((Map<?, ?>) event).get("table");
                            Object pk = ((Map<?, ?>) event).get("primaryKey");
                            targetTopic = table == null ? null : TABLE_TOPIC.get(String.valueOf(table));
                            if (table != null && pk != null) {
                                eventKey = table + ":" + pk;
                            }
                            payload = Json.write(event);
                        }
                    } catch (Exception e) {
                        LOG.warn("DLQ 记录无法解析，跳过: {}", e.getMessage());
                    }
                    if (onlyType != null && !onlyType.equals(errorType)) {
                        skipped++;
                        continue;
                    }
                    if (targetTopic == null || payload == null) {
                        // raw 型死信（JSON 都解析不了）不能自动重放，必须人工看
                        skipped++;
                        LOG.info("跳过不可自动重放的死信: errorType={} offset={}", errorType, record.offset());
                        continue;
                    }
                    if (dryRun) {
                        LOG.info("[dry-run] 将重放 {} -> {}（{}）", errorType, targetTopic, payload.length());
                        replayed++;
                        continue;
                    }
                    // key 必须与在线写入一致（table:pk）：否则重放的事件会落到别的分区，
                    // 与同文档的新事件不再同分区有序，版本比较之外又多一层乱序（§5.2 第 1 条）。
                    producer.send(new ProducerRecord<String, String>(targetTopic, eventKey, payload))
                            .get(15, TimeUnit.SECONDS);
                    replayed++;
                    byTopic.merge(targetTopic, 1, Integer::sum);
                }
                consumer.commitSync();
                if (limit > 0 && scanned > limit) {
                    break;
                }
            }
        }
        System.out.println(String.format("DLQ 重放完成：扫描 %d 条，重放 %d 条，跳过 %d 条%s",
                scanned, replayed, skipped, dryRun ? "（dry-run，未真正发送）" : ""));
        if (!byTopic.isEmpty()) {
            System.out.println("按 topic 分布: " + byTopic);
        }
        // 有跳过项时返回 2，提醒人工处理；全跳过（例如全是 raw 型）也算需要人工
        return skipped > 0 ? 2 : 0;
    }
}

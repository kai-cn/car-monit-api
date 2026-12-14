/*
 * @description 控制台落地端。不连 Kafka，把契约信封按行打印到标准输出。
 *              用途：1) 没有 Kafka 的现场验证 AMQP→信封 这一段是否通；
 *                    2) 排查「字段映射对不对」时直接肉眼看 JSON，不用去 Kafka 里翻。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 控制台落地端。
 *
 * <p>输出约定：<b>信封走 stdout，DLQ 与诊断信息走 stderr</b>。这样
 * {@code java -jar bridge.jar > envelopes.jsonl} 得到的是一份干净的 JSON Lines，
 * 可以直接喂给 {@code jq} 或作为契约 golden 样本。</p>
 */
public final class StdoutSink implements EnvelopeSink {

    private static final Logger LOG = LoggerFactory.getLogger(StdoutSink.class);

    private final AtomicLong sent = new AtomicLong();
    private final AtomicLong deadLettered = new AtomicLong();

    @Override
    public boolean send(Map<String, Object> envelope) {
        // println 是同步的，返回即代表已刷出（除非下游管道阻塞）
        System.out.println(Json.write(envelope));
        System.out.flush();
        sent.incrementAndGet();
        return true;
    }

    @Override
    public void deadLetter(String rawBody, String reasonCode, String detail) {
        deadLettered.incrementAndGet();
        Map<String, Object> record = new LinkedHashMap<String, Object>();
        record.put("schemaVersion", 1);
        record.put("stage", "iotda-bridge");
        record.put("reasonCode", reasonCode);
        record.put("detail", detail);
        record.put("receivedAt", Instant.now().toString());
        record.put("rawBody", rawBody);
        // DLQ 走 stderr，避免污染 stdout 的 JSON Lines
        System.err.println("[DLQ] " + Json.write(record));
        System.err.flush();
        LOG.warn("消息进入 DLQ: reason={} detail={}", reasonCode, detail);
    }

    @Override
    public void flush() {
        System.out.flush();
        System.err.flush();
    }

    @Override
    public long sentCount() {
        return sent.get();
    }

    @Override
    public long failedCount() {
        return 0L;
    }

    @Override
    public long deadLetteredCount() {
        return deadLettered.get();
    }

    @Override
    public void close() {
        flush();
    }
}

/*
 * @description CDC 采集进程入口。两种模式：
 *              cdc    —— Debezium + pgoutput，监听 8 张 ODS 流水表；
 *              outbox —— 轮询 search_sync_outbox_v2，适用于 GaussDB 不支持逻辑解码的环境。
 *              两种模式产出同一 v2 契约、同一组 Kafka topic。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 * @usage
 *   java -jar flink-trail-cdc.jar --mode=cdc --bootstrap-servers=127.0.0.1:9092 \
 *        --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi' --jdbc-user=gaussdb --jdbc-password=gaussdb \
 *        --slot=car_monit_search_sync_v2 --publication=search_sync_v2_pub --offset-file=/data/cdc/offsets.dat
 */
package com.ruoyi.flink.cdc;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.HashMap;
import java.util.Map;
import java.util.Properties;

/**
 * 采集进程入口。
 */
public final class CdcCaptureMain {

    private static final Logger LOG = LoggerFactory.getLogger(CdcCaptureMain.class);

    private CdcCaptureMain() {
    }

    public static void main(String[] args) throws Exception {
        Map<String, String> opts = parse(args);
        String mode = opts.getOrDefault("mode", "cdc");
        String bootstrap = opts.getOrDefault("bootstrap-servers", "127.0.0.1:9092");
        String flowTopic = opts.getOrDefault("topic-flow", "search-sync-v2-flow");
        String feeTopic = opts.getOrDefault("topic-fee", "search-sync-v2-fee");
        String trailTopic = opts.getOrDefault("topic-trail", "search-sync-v2-trail");
        String dlqTopic = opts.getOrDefault("dlq-topic", "search-sync-v2-dlq");
        String jdbcUrl = opts.get("jdbc-url");
        if (jdbcUrl == null) {
            throw new IllegalArgumentException("缺少 --jdbc-url");
        }
        String user = opts.getOrDefault("jdbc-user", "gaussdb");
        String password = opts.getOrDefault("jdbc-password", "");
        String schema = opts.getOrDefault("schema", "jl_data01");

        EventPublisher publisher = new EventPublisher(bootstrap, flowTopic, feeTopic, trailTopic, dlqTopic);
        final AutoCloseable closeable;

        if ("outbox".equals(mode)) {
            int batch = Integer.parseInt(opts.getOrDefault("batch", "200"));
            OutboxRelay relay = new OutboxRelay(jdbcUrl, user, password, schema, batch, publisher);
            Thread thread = new Thread(() -> {
                try {
                    relay.run();
                } catch (Exception e) {
                    LOG.error("Outbox relay 退出", e);
                    System.exit(2);
                }
            }, "outbox-relay-v2");
            thread.setDaemon(false);
            thread.start();
            closeable = relay;
            LOG.info("运行模式: outbox");
        } else {
            String slot = opts.getOrDefault("slot", "car_monit_search_sync_v2");
            String publication = opts.getOrDefault("publication", "search_sync_v2_pub");
            String offsetFile = opts.getOrDefault("offset-file", "/tmp/cdc-offsets.dat");
            DebeziumCapture.ensureParent(offsetFile);
            Properties props = DebeziumCapture.properties(jdbcUrl, user, password, schema, slot, publication, offsetFile);
            DebeziumCapture capture = new DebeziumCapture(props, publisher, new JsonRecordMapper());
            capture.start();
            closeable = capture;
            LOG.info("运行模式: cdc, slot={}, publication={}", slot, publication);
        }

        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            LOG.info("收到停机信号，正在关闭...");
            try {
                closeable.close();
            } catch (Exception ignored) {
                // ignore
            }
            publisher.close();
        }));
        Thread.currentThread().join();
    }

    private static Map<String, String> parse(String[] args) {
        Map<String, String> map = new HashMap<String, String>();
        for (String arg : args) {
            if (!arg.startsWith("--")) {
                continue;
            }
            int eq = arg.indexOf('=');
            if (eq > 0) {
                map.put(arg.substring(2, eq), arg.substring(eq + 1));
            } else {
                map.put(arg.substring(2), "true");
            }
        }
        return map;
    }
}

/*
 * @description Debezium Embedded 采集器：pgoutput 逻辑复制 → v2 契约 → Kafka。
 *              位点存文件（测试）/ 可替换为 Kafka offset store（生产）；
 *              publication/slot 必须由 DBA 预先创建（autocreate=disabled），
 *              避免 Debezium 自建 slot 导致 backfill 期间的变更丢失。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.cdc;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import io.debezium.engine.DebeziumEngine;
import io.debezium.engine.format.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.util.Properties;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

/**
 * CDC 采集器。
 */
public final class DebeziumCapture implements AutoCloseable {

    private static final Logger LOG = LoggerFactory.getLogger(DebeziumCapture.class);

    private final DebeziumEngine<io.debezium.engine.ChangeEvent<String, String>> engine;
    /**
     * 必须是守护线程：Debezium 的引擎线程是非守护的，main 抛异常后它会让 JVM 继续活着，
     * 容器 restart 策略永远等不到退出——「CDC 死了但容器 Up」正是这么来的。
     */
    private final ExecutorService executor = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "debezium-engine");
        t.setDaemon(true);
        return t;
    });
    private final AtomicLong ok = new AtomicLong();
    private final AtomicLong failed = new AtomicLong();
    /**
     * 引擎失败原因。Debezium 的完成回调跑在它自己的线程里，只打日志的话主进程会一直活着——
     * 容器 restart 策略看不到退出，运维也看不到任何异常，CDC 死了却显示 Up。
     */
    private final java.util.concurrent.atomic.AtomicReference<Throwable> failure =
            new java.util.concurrent.atomic.AtomicReference<Throwable>();

    /** 指标为可选项：单元测试与最小化部署不需要它，传 null 时全部降级为 no-op。 */
    private final CdcMetrics metrics;

    public DebeziumCapture(Properties props, EventPublisher publisher, JsonRecordMapper mapper) {
        this(props, publisher, mapper, null);
    }

    public DebeziumCapture(Properties props, EventPublisher publisher, JsonRecordMapper mapper,
                           CdcMetrics metrics) {
        this.metrics = metrics;
        this.engine = DebeziumEngine.create(Json.class)
                .using(props)
                .notifying(record -> onRecord(record, publisher, mapper))
                .using((success, message, error) -> {
                    if (!success) {
                        failure.compareAndSet(null, error == null
                                ? new IllegalStateException("Debezium 引擎异常退出: " + message) : error);
                        LOG.error("Debezium 引擎退出: {}", message, error);
                    } else {
                        LOG.info("Debezium 引擎正常退出: {}", message);
                    }
                })
                .build();
    }

    public void start() {
        executor.submit(engine);
        LOG.info("CDC 采集已启动");
    }

    /**
     * 引擎是否已经死掉。调用方必须轮询它并主动退出进程，
     * 否则「采集挂了但进程还在」会静默持续数天（v0.3.2 复审 B-3）。
     */
    public void assertAlive() {
        Throwable error = failure.get();
        if (error != null) {
            throw new IllegalStateException("CDC 引擎已退出，停止进程以触发重启/告警", error);
        }
        if (executor.isTerminated() && failure.get() == null) {
            throw new IllegalStateException("CDC 执行线程已终止但未报告原因，停止进程以触发重启/告警");
        }
    }

    /** 心跳记录识别：Debezium 的心跳 schema 名固定，payload 里只有 ts_ms。 */
    private static boolean isHeartbeat(String value) {
        return value.contains("io.debezium.connector.common.Heartbeat");
    }

    /**
     * 故障注入：把引擎标记为「已死」，但不关线程、不退进程。
     *
     * <p>为什么需要这个钩子：验收用例 A6 要证明「引擎挂了 → 进程以非 0 退出」。
     * 真实故障（网络断、slot 被删）在 PG connector 里是可重试错误，Debezium 会自己
     * 退避重连，测试里既不可控也可能永远不触发；直接 SIGTERM 又只验证了关闭钩子，
     * 与 B-3 要防的场景（引擎死、容器 Up）无关。因此用一个显式开关模拟「引擎停止回调
     * 报告失败」这一确定事件，主循环必须据此退出。
     *
     * <p>仅在 {@code --fail-after-ms} 传入时由 {@link CdcCaptureMain} 调用，生产不触发。
     */
    void injectFailure(Throwable cause) {
        failure.compareAndSet(null, cause);
        LOG.error("已注入引擎故障（验收用）: {}", cause.getMessage());
    }

    private void onRecord(io.debezium.engine.ChangeEvent<String, String> record,
                          EventPublisher publisher, JsonRecordMapper mapper) {
        String value = record.value();
        if (value == null) {
            return;
        }
        // 心跳不是变更：Debezium 每 heartbeat.interval.ms 发一条，payload 只有 ts_ms。
        // 不在这里跳过就会被 JsonRecordMapper 判成 unmapped_record 丢进 DLQ——
        // 实测 10s 一条，一天 8640 条，dlq_total>0 的告警会长期常亮，真正的毒丸反而被淹掉。
        if (isHeartbeat(value)) {
            return;
        }
        ChangeEvent event;
        try {
            event = mapper.map(value);
        } catch (Exception e) {
            // 只有「解析/投影」失败才是毒丸：写 DLQ 后继续
            LOG.error("解析变更失败: {}", e.getMessage());
            publishDlqOrStop(publisher, value, "mapping_error", e.getMessage());
            failed.incrementAndGet();
            if (metrics != null) {
                metrics.recordFailed();
                metrics.recordDlq();
            }
            return;
        }
        if (event == null) {
            publishDlqOrStop(publisher, value, "unmapped_record", "table not registered or missing key/time");
            failed.incrementAndGet();
            if (metrics != null) {
                metrics.recordFailed();
                metrics.recordDlq();
            }
            return;
        }
        try {
            publisher.publish(event);
        } catch (Exception e) {
            // Kafka 发送失败是传输故障，不是毒丸：必须抛出，让 engine 停止、slot 的 confirmed_flush_lsn 不推进。
            // 写 DLQ 后继续会让这条真实变更永久丢失（v0.3 评审 B7）。
            throw new IllegalStateException("Kafka 发送失败，停止采集以保留位点: " + e.getMessage(), e);
        }
        long n = ok.incrementAndGet();
        if (n % 200 == 0) {
            try {
                // 每 200 条刷一次 producer 并检查异步失败：避免位点长期领先于未落盘 Kafka 的消息，
                // 同时把逐条同步阻塞换成微批发送（配合 external_gte 版本号，重放幂等）。
                publisher.flush();
            } catch (Exception e) {
                throw new IllegalStateException("Kafka 批量发送失败，停止采集以保留位点: " + e.getMessage(), e);
            }
        }
        if (metrics != null) {
            metrics.recordPublished(lagMillis(event));
        }
        if (n % 1000 == 0) {
            LOG.info("已发布 {} 条事件，失败 {}", n, failed.get());
        }
    }

    /**
     * 事件时延：now - commitTime。commitTime 解析失败时退回业务时间，
     * 两者都不可用时返回 -1（不计入 p99，避免把「没有时间戳」当成 0 延迟）。
     */
    private static long lagMillis(ChangeEvent event) {
        long now = System.currentTimeMillis();
        if (event.getCommitTime() != null) {
            try {
                return now - com.ruoyi.flink.common.time.TimeSupport.parse(event.getCommitTime()).toEpochMilli();
            } catch (RuntimeException ignored) {
                // 落到业务时间
            }
        }
        if (event.getEventTimeMillis() > 0) {
            return now - event.getEventTimeMillis();
        }
        return -1L;
    }

    private void publishDlqOrStop(EventPublisher publisher, String raw, String type, String reason) {
        try {
            publisher.publishDlq(raw, type, reason);
        } catch (Exception dlqError) {
            throw new IllegalStateException("DLQ 写入失败，停止采集", dlqError);
        }
    }

    @Override
    public void close() {
        try {
            engine.close();
        } catch (Exception e) {
            LOG.warn("关闭 Debezium 失败: {}", e.getMessage());
        }
        executor.shutdown();
        try {
            executor.awaitTermination(10, TimeUnit.SECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    /** 由命令行参数构造 Debezium 配置。 */
    public static Properties properties(String jdbcUrl, String user, String password, String schema,
                                        String slot, String publication, String offsetFile) {
        JdbcUrl parsed = JdbcUrl.parse(jdbcUrl);
        Properties props = new Properties();
        // name 是 EmbeddedEngine 的必填项，缺了会直接 "The 'name' value is invalid" 起不来。
        // 之前整份配置 22 个 setProperty 都没有它，CDC 一次都没真正跑起来过。
        props.setProperty("name", "car-monit-cdc-v2");
        props.setProperty("connector.class", "io.debezium.connector.postgresql.PostgresConnector");
        props.setProperty("plugin.name", "pgoutput");
        props.setProperty("slot.name", slot);
        props.setProperty("publication.name", publication);
        props.setProperty("publication.autocreate.mode", "disabled");
        props.setProperty("slot.drop.on.stop", "false");
        props.setProperty("database.hostname", parsed.host);
        props.setProperty("database.port", String.valueOf(parsed.port));
        props.setProperty("database.user", user);
        props.setProperty("database.password", password);
        props.setProperty("database.dbname", parsed.database);
        props.setProperty("schema.include.list", schema);
        props.setProperty("topic.prefix", "cdc-v2");
        // PG connector 只认 always/never/initial_only/initial/custom；
        // no_data 是 MySQL/SQLServer 的取值，写在这里会让连接器启动即失败。存量由 backfill 负责，故用 never。
        props.setProperty("snapshot.mode", "never");
        props.setProperty("decimal.handling.mode", "double");
        props.setProperty("time.precision.mode", "adaptive_time_microseconds");
        props.setProperty("heartbeat.interval.ms", "10000");
        props.setProperty("max.batch.size", "4096");
        props.setProperty("poll.interval.ms", "200");
        props.setProperty("max.queue.size", "8192");
        props.setProperty("offset.flush.interval.ms", "5000");
        props.setProperty("offset.storage.file.filename", offsetFile);
        props.setProperty("tombstones.on.delete", "false");

        StringBuilder tables = new StringBuilder();
        for (TableSpec spec : SearchTables.all()) {
            if ("trail".equals(spec.logicalName())) {
                continue;
            }
            if (tables.length() > 0) {
                tables.append(',');
            }
            tables.append(schema).append('.').append(spec.physicalTable());
        }
        props.setProperty("table.include.list", tables.toString());
        return props;
    }

    static void ensureParent(String file) {
        File f = new File(file);
        File parent = f.getParentFile();
        if (parent != null && !parent.exists() && !parent.mkdirs()) {
            throw new IllegalStateException("无法创建 offset 目录: " + parent);
        }
    }

    /** 解析 jdbc:postgresql://host:port/db?xxx。 */
    static final class JdbcUrl {
        final String host;
        final int port;
        final String database;

        JdbcUrl(String host, int port, String database) {
            this.host = host;
            this.port = port;
            this.database = database;
        }

        static JdbcUrl parse(String url) {
            String rest = url.replaceFirst("^jdbc:postgresql://", "");
            int slash = rest.indexOf('/');
            if (slash < 0) {
                throw new IllegalArgumentException("非法 JDBC URL: " + url);
            }
            String hostPort = rest.substring(0, slash);
            String db = rest.substring(slash + 1);
            int q = db.indexOf('?');
            if (q >= 0) {
                db = db.substring(0, q);
            }
            String host = hostPort;
            int port = 5432;
            int colon = hostPort.lastIndexOf(':');
            if (colon > 0) {
                host = hostPort.substring(0, colon);
                port = Integer.parseInt(hostPort.substring(colon + 1));
            }
            return new JdbcUrl(host, port, db);
        }
    }
}

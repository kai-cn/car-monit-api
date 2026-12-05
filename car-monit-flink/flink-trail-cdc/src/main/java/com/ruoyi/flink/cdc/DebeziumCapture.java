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
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private final AtomicLong ok = new AtomicLong();
    private final AtomicLong failed = new AtomicLong();

    public DebeziumCapture(Properties props, EventPublisher publisher, JsonRecordMapper mapper) {
        this.engine = DebeziumEngine.create(Json.class)
                .using(props)
                .notifying(record -> onRecord(record, publisher, mapper))
                .using((success, message, error) -> {
                    if (!success) {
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

    private void onRecord(io.debezium.engine.ChangeEvent<String, String> record,
                          EventPublisher publisher, JsonRecordMapper mapper) {
        String value = record.value();
        if (value == null) {
            return;
        }
        try {
            ChangeEvent event = mapper.map(value);
            if (event == null) {
                publisher.publishDlq(value, "unmapped_record", "table not registered or missing key/time");
                failed.incrementAndGet();
                return;
            }
            publisher.publish(event);
            long n = ok.incrementAndGet();
            if (n % 1000 == 0) {
                LOG.info("已发布 {} 条事件，失败 {}", n, failed.get());
            }
        } catch (Exception e) {
            LOG.error("处理变更失败: {}", e.getMessage());
            try {
                publisher.publishDlq(value, e.getClass().getSimpleName(), String.valueOf(e.getMessage()));
                failed.incrementAndGet();
            } catch (Exception dlqError) {
                throw new IllegalStateException("DLQ 写入失败，停止采集", dlqError);
            }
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
        props.setProperty("snapshot.mode", "no_data");
        props.setProperty("decimal.handling.mode", "double");
        props.setProperty("time.precision.mode", "adaptive_time_microseconds");
        props.setProperty("heartbeat.interval.ms", "10000");
        props.setProperty("max.batch.size", "2048");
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

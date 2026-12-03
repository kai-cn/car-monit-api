/*
 * @description ES 同步模块配置。命令行、环境变量两级覆盖，禁止在代码里硬编码连接串与批次大小：
 *              批次、重试、刷新间隔都会随集群规格调整，属于运维参数而非编译期常量。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.es;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * ES 同步配置（不可变）。
 */
public final class EsConfig {

    private final Map<String, String> values = new LinkedHashMap<String, String>();

    private EsConfig() {
    }

    public static EsConfig defaults() {
        EsConfig config = new EsConfig();
        config.put("jdbc.url", "jdbc:postgresql://127.0.0.1:5432/RuoYi?currentSchema=jl_data01");
        config.put("jdbc.username", "gaussdb");
        config.put("jdbc.password", "");
        config.put("jdbc.schema", "jl_data01");

        config.put("es.url", "http://127.0.0.1:9200");
        config.put("es.username", "");
        config.put("es.password", "");
        config.put("es.connect.timeout.ms", "3000");
        config.put("es.read.timeout.ms", "60000");
        config.put("es.shards", "1");
        config.put("es.replicas", "0");
        config.put("es.bulk.size", "500");
        config.put("es.bulk.max-retries", "4");
        // 预建索引窗口：读侧要覆盖「最近一年」查询，多留 1 个月余量
        config.put("es.bootstrap.months", "13");

        config.put("relay.batch.size", "500");
        config.put("relay.poll.interval.ms", "2000");
        config.put("relay.max-retry", "5");
        config.put("relay.duration.seconds", "0");
        config.put("relay.once", "false");

        config.put("backfill.batch.size", "2000");
        config.put("backfill.days", "7");
        config.put("backfill.from", "");
        config.put("backfill.to", "");
        config.put("backfill.table", "snapshot_flow");
        config.put("backfill.limit", "0");

        config.put("reconcile.days", "7");
        config.put("reconcile.bucket.hours", "24");
        config.put("reconcile.drift.ratio", "0.001");
        config.put("reconcile.repair", "false");
        // 空表示三张表全对账；单表排查时指定 snapshot_flow / fee_records / trail_fitting
        config.put("reconcile.table", "");

        config.put("bench.duration.seconds", "30");
        config.put("bench.threads", "8");
        config.put("bench.warmup.seconds", "5");
        config.put("bench.table", "snapshot_flow");
        return config;
    }

    /**
     * 解析 {@code --key=value} / {@code --key value} 形式的参数。
     */
    public static EsConfig parse(String[] args) {
        EsConfig config = defaults();
        for (int i = 0; i < args.length; i++) {
            String arg = args[i];
            if (!arg.startsWith("--")) {
                continue;
            }
            String key;
            String value;
            int eq = arg.indexOf('=');
            if (eq > 0) {
                key = arg.substring(2, eq);
                value = arg.substring(eq + 1);
            } else {
                key = arg.substring(2);
                value = i + 1 < args.length && !args[i + 1].startsWith("--") ? args[++i] : "true";
            }
            config.put(key, value);
        }
        config.applyEnvironment();
        return config;
    }

    /** 环境变量覆盖：ES_URL / ES_JDBC_URL / ES_JDBC_USER / ES_JDBC_PASSWORD。 */
    private void applyEnvironment() {
        Map<String, String> mapping = new LinkedHashMap<String, String>();
        mapping.put("ES_URL", "es.url");
        mapping.put("ES_USERNAME", "es.username");
        mapping.put("ES_PASSWORD", "es.password");
        mapping.put("ES_JDBC_URL", "jdbc.url");
        mapping.put("ES_JDBC_USER", "jdbc.username");
        mapping.put("ES_JDBC_PASSWORD", "jdbc.password");
        mapping.put("ES_JDBC_SCHEMA", "jdbc.schema");
        for (Map.Entry<String, String> entry : mapping.entrySet()) {
            String value = System.getenv(entry.getKey());
            if (value != null && !value.isEmpty()) {
                values.put(entry.getValue(), value);
            }
        }
    }

    private void put(String key, String value) {
        if (value != null) {
            values.put(key, value);
        }
    }

    public String get(String key) {
        String value = values.get(key);
        if (value == null) {
            throw new IllegalArgumentException("缺少配置项: " + key);
        }
        return value;
    }

    public String get(String key, String defaultValue) {
        String value = values.get(key);
        return value == null || value.isEmpty() ? defaultValue : value;
    }

    public int getInt(String key) {
        return Integer.parseInt(get(key).trim());
    }

    public long getLong(String key) {
        return Long.parseLong(get(key).trim());
    }

    public boolean getBoolean(String key) {
        return Boolean.parseBoolean(get(key).trim());
    }

    public String jdbcUrl() {
        return get("jdbc.url");
    }

    public String jdbcUser() {
        return get("jdbc.username");
    }

    public String jdbcPassword() {
        return get("jdbc.password", "");
    }

    public String schema() {
        return get("jdbc.schema", "jl_data01");
    }
}

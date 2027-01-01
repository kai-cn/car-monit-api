/*
 * @description 作业配置。所有可调参数集中在此，禁止在算子中硬编码超时/阈值：
 *              7 天切分、60 秒乱序、30 天状态 TTL、15 秒发布节流都是会随业务调整的运营参数，
 *              必须支持命令行、环境变量、配置文件三级覆盖。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.config;

import java.io.FileInputStream;
import java.io.InputStream;
import java.io.Serializable;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Properties;

/**
 * 轨迹作业配置（不可变，构造后只读）。
 */
public class PipelineOptions implements Serializable {

    private static final long serialVersionUID = 1L;

    private final Properties props = new Properties();

    private PipelineOptions() {
    }

    public static PipelineOptions defaults() {
        PipelineOptions options = new PipelineOptions();
        options.put("kafka.bootstrap.servers", "127.0.0.1:9092");
        options.put("kafka.topic.raw", "device-raw-data");
        options.put("kafka.group.id", "flink-trail-job-v2");
        options.put("kafka.startup.mode", "earliest");
        options.put("kafka.topic.dlq", "trail-invalid-dlq");
        options.put("kafka.topic.late", "trail-late-events");
        options.put("kafka.topic.version", "trail-version-events");

        options.put("job.parallelism", "2");
        options.put("job.checkpoint.dir", "");
        options.put("job.checkpoint.interval.ms", "60000");
        options.put("job.checkpoint.timeout.ms", "600000");
        options.put("job.checkpoint.min-pause.ms", "30000");
        options.put("job.state.ttl.days", "30");
        options.put("job.state.backend", "hashmap");
        // TaskManager 进程崩溃后，standalone 集群要等外部 supervisor 拉起并完成注册；
        // 默认 3 次 × 10s 的窗口在 2 核沙箱实测不够（TM 未注册即耗尽重试，作业永久 FAILED）。
        // 10 次 × 10s 覆盖约 100s 的恢复窗口，仍保留上限避免毒丸无限重启。
        options.put("job.restart.max-attempts", "10");
        options.put("job.restart.delay.ms", "10000");
        options.put("job.watermark.seconds", "60");
        options.put("job.watermark.idleness.seconds", "30");

        options.put("jdbc.url", "jdbc:postgresql://127.0.0.1:5432/RuoYi?currentSchema=jl_data01");
        options.put("jdbc.username", "gaussdb");
        options.put("jdbc.password", "");
        options.put("jdbc.batch.size", "200");
        options.put("jdbc.flush.interval.ms", "5000");
        options.put("jdbc.schema", "jl_data01");
        options.put("sink.raw.enabled", "true");
        options.put("sink.raw.archive.enabled", "true");
        options.put("sink.outbox.enabled", "true");
        // 68 号 §6 P2-10：幂等删除窗口按生产最长轨迹（7 天）+1 天固化，不再隐式依赖 max-duration
        options.put("sink.trail.delete.window.hours", "192");
        // 68 号 §6 P0-2：v3 新表（entime 月分区）双写开关，切读前保持 false
        options.put("sink.trail.v3.enabled", "false");
        options.put("sink.trail.v3.table", "zdata_trail_fitting_v3");
        // BUG-06 第二层：毒丸熔断（拒绝率滑窗）与入库侧拒绝落 DLQ
        options.put("sink.circuit.enabled", "true");
        options.put("sink.circuit.window", "1000");
        options.put("sink.circuit.min-events", "200");
        options.put("sink.circuit.reject-ratio", "0.5");
        options.put("sink.reject.dlq.enabled", "true");

        options.put("redis.enabled", "false");
        options.put("redis.host", "127.0.0.1");
        options.put("redis.port", "6379");
        options.put("redis.password", "");
        // Redis Cluster 模式（生产 6 节点）：非空时优先走 RedisClusterClient（slot 路由）；其次 Sentinel；最后单机 host/port
        options.put("redis.cluster.nodes", "");
        // Redis TLS：true 时所有模式使用 TLS 连接（CA 由 JVM trustStore 提供）
        options.put("redis.ssl", "false");
        // Sentinel 高可用：两者都非空时优先走 Sentinel（MasterReplica 自动跟随主库切换），否则退回单机 host/port
        options.put("redis.sentinel.master", "");
        options.put("redis.sentinel.nodes", "127.0.0.1:26379");
        options.put("redis.ttl.seconds", "604800");

        // 轨迹切分：与当前末点比较；出入口事件可提前闭合；48h 兜底防止异常车辆形成巨型轨迹
        options.put("trail.split.gap.ms", String.valueOf(7L * 24 * 3600 * 1000));
        // 与断链窗口对齐：正常情况下轨迹由「出口事件」闭合，时长上限只是兜底；
        // 若设得比断链窗口小，会让文档要求的 7 天规则永远无法触发。
        options.put("trail.split.max-duration.ms", String.valueOf(7L * 24 * 3600 * 1000));
        options.put("trail.split.close-on-exit", "true");
        options.put("trail.split.reopen-window.ms", String.valueOf(2L * 3600 * 1000));
        options.put("trail.split.idle-close.ms", String.valueOf(20L * 60 * 1000));
        options.put("trail.max.points", "5000");
        options.put("trail.publish.interval.ms", "15000");
        options.put("trail.publish.idle.ms", "60000");
        options.put("trail.dedup.ttl.ms", String.valueOf(7L * 24 * 3600 * 1000));
        options.put("trail.dedup.max-per-key", "20000");
        options.put("trail.plate.key-with-color", "false");
        // trailtype 口径：cross-province（默认，路段=1/跨省或不完整=0）| completeness（仅看证据是否齐全）
        options.put("trail.type.policy", "cross-province");
        options.put("trail.type.home-province", "36");

        options.put("dictionary.file", "");
        options.put("dictionary.db.enabled", "true");
        return options;
    }

    /**
     * 从配置文件 + 命令行参数构建。
     *
     * @param args 形如 {@code --kafka.bootstrap.servers=host:9092} 或 {@code --config=/path/app.properties}
     */
    public static PipelineOptions fromArgs(String[] args) {
        PipelineOptions options = defaults();
        if (args != null) {
            for (int i = 0; i < args.length; i++) {
                String arg = args[i];
                if (!arg.startsWith("--")) {
                    continue;
                }
                String body = arg.substring(2);
                int eq = body.indexOf('=');
                String key;
                String value;
                if (eq > 0) {
                    key = body.substring(0, eq);
                    value = body.substring(eq + 1);
                } else {
                    key = body;
                    value = i + 1 < args.length && !args[i + 1].startsWith("--") ? args[++i] : "true";
                }
                if ("config".equals(key)) {
                    options.loadFile(value);
                } else {
                    options.put(key, value);
                }
            }
        }
        options.applyEnvironment();
        return options;
    }

    public static PipelineOptions fromProperties(Properties properties) {
        PipelineOptions options = defaults();
        for (String name : properties.stringPropertyNames()) {
            options.put(name, properties.getProperty(name));
        }
        return options;
    }

    /** 环境变量覆盖：TRAIL_KAFKA_BOOTSTRAP → kafka.bootstrap.servers。 */
    private void applyEnvironment() {
        Map<String, String> envMapping = new LinkedHashMap<String, String>();
        envMapping.put("TRAIL_KAFKA_BOOTSTRAP", "kafka.bootstrap.servers");
        envMapping.put("TRAIL_KAFKA_TOPIC", "kafka.topic.raw");
        envMapping.put("TRAIL_KAFKA_GROUP", "kafka.group.id");
        envMapping.put("TRAIL_JDBC_URL", "jdbc.url");
        envMapping.put("TRAIL_JDBC_USER", "jdbc.username");
        envMapping.put("TRAIL_JDBC_PASSWORD", "jdbc.password");
        envMapping.put("TRAIL_CHECKPOINT_DIR", "job.checkpoint.dir");
        envMapping.put("TRAIL_PARALLELISM", "job.parallelism");
        envMapping.put("TRAIL_DICTIONARY_FILE", "dictionary.file");
        envMapping.put("TRAIL_REDIS_ENABLED", "redis.enabled");
        envMapping.put("TRAIL_REDIS_HOST", "redis.host");
        envMapping.put("TRAIL_REDIS_PORT", "redis.port");
        envMapping.put("TRAIL_REDIS_PASSWORD", "redis.password");
        envMapping.put("TRAIL_REDIS_SSL_ENABLED", "redis.ssl");
        envMapping.put("TRAIL_REDIS_CLUSTER_NODES", "redis.cluster.nodes");
        envMapping.put("TRAIL_REDIS_SENTINEL_MASTER", "redis.sentinel.master");
        envMapping.put("TRAIL_REDIS_SENTINEL_NODES", "redis.sentinel.nodes");
        for (Map.Entry<String, String> entry : envMapping.entrySet()) {
            String value = System.getenv(entry.getKey());
            if (value != null && !value.isEmpty()) {
                put(entry.getValue(), value);
            }
        }
    }

    private void loadFile(String path) {
        try (InputStream in = new FileInputStream(path)) {
            Properties loaded = new Properties();
            loaded.load(in);
            for (String name : loaded.stringPropertyNames()) {
                put(name, loaded.getProperty(name));
            }
        } catch (Exception e) {
            throw new IllegalArgumentException("配置文件加载失败: " + path, e);
        }
    }

    private void put(String key, String value) {
        if (value != null) {
            props.setProperty(key, value);
        }
    }

    public String get(String key) {
        String value = props.getProperty(key);
        if (value == null) {
            throw new IllegalArgumentException("缺少配置项: " + key);
        }
        return value;
    }

    public String get(String key, String defaultValue) {
        String value = props.getProperty(key);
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

    public String kafkaBootstrap() {
        return get("kafka.bootstrap.servers");
    }

    public String rawTopic() {
        return get("kafka.topic.raw");
    }

    public String groupId() {
        return get("kafka.group.id");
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

    public int parallelism() {
        return getInt("job.parallelism");
    }

    public long splitGapMs() {
        return getLong("trail.split.gap.ms");
    }

    public long maxTripDurationMs() {
        return getLong("trail.split.max-duration.ms");
    }

    public boolean closeOnExit() {
        return getBoolean("trail.split.close-on-exit");
    }

    public long reopenWindowMs() {
        return getLong("trail.split.reopen-window.ms");
    }

    public int maxPoints() {
        return getInt("trail.max.points");
    }

    public long publishIntervalMs() {
        return getLong("trail.publish.interval.ms");
    }

    public long idlePublishMs() {
        return getLong("trail.publish.idle.ms");
    }

    public boolean plateKeyWithColor() {
        return getBoolean("trail.plate.key-with-color");
    }

    public String trailTypePolicy() {
        return get("trail.type.policy", "cross-province");
    }

    public String homeProvince() {
        return get("trail.type.home-province", "36");
    }

    public String dictionaryFile() {
        return get("dictionary.file", "");
    }

    /** 导出全部配置用于启动日志（密码脱敏）。 */
    public Map<String, String> describe() {
        Map<String, String> map = new LinkedHashMap<String, String>();
        for (String name : props.stringPropertyNames()) {
            String value = props.getProperty(name);
            if (name.toLowerCase().contains("password") && value != null && !value.isEmpty()) {
                value = "******";
            }
            map.put(name, value);
        }
        return map;
    }
}

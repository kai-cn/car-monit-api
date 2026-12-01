package com.ruoyi.base.flink.config;

import lombok.Data;

import java.io.InputStream;
import java.io.Serializable;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Properties;

/**
 * 车辆轨迹 Flink 作业配置。
 *
 * <p>默认值可通过 classpath:flink/trail-job.properties 覆盖，
 * 系统属性（-Dkey=value）优先级最高，便于容器化部署。</p>
 */
@Data
public class TrailJobConfig implements Serializable {

    private static final long serialVersionUID = 1L;

    private String jobName = "vehicle-trail-job";
    private String jobVersion = "1.0.0";
    private int parallelism = 1;

    private long checkpointIntervalMs = 60_000L;
    private long checkpointTimeoutMs = 600_000L;
    private long checkpointMinPauseMs = 30_000L;
    private boolean rocksdbEnabled = false;
    private String checkpointStorage = "";

    private String kafkaBootstrapServers = "127.0.0.1:9092";
    private List<String> kafkaInputTopics = new ArrayList<>(Arrays.asList("device-raw-data"));
    private String kafkaGroupId = "flink-vehicle-trail";
    private String kafkaStartFrom = "latest";
    private String kafkaDictionaryTopic = "";

    private String redisUri = "redis://127.0.0.1:6379/0";
    private String redisLiveKeyPrefix = "trail:realtime:";
    private long redisLiveTtlSeconds = 7L * 24 * 3600;
    private int redisSinkMaxRetry = 3;

    private String gaussUrl = "";
    private String gaussUsername = "";
    private String gaussPassword = "";
    private String gaussSchema = "jl_data01";
    private String gaussLatestTable = "zdata_trail_fitting";
    private String gaussVersionTable = "zdata_trail_fitting_version";
    private String gaussOutboxTable = "search_sync_outbox";
    private String gaussDlqTable = "flink_trail_sink_dlq";
    private boolean gaussWriteLatest = true;
    private boolean gaussWriteVersion = true;
    private boolean gaussWriteOutbox = true;
    private boolean gaussAutoCreate = true;
    private int gaussBatchSize = 200;
    private long gaussFlushIntervalMs = 500L;

    private boolean dlqEnabled = true;
    private String trailVersionTopic = "";
    private String kafkaDlqTopic = "";

    private long pendingRetryMs = 60_000L;
    private long idleCloseMs = 12L * 3600 * 1000;
    private long watermarkOutOfOrdernessMs = 60_000L;
    private long watermarkIdlenessMs = 600_000L;
    private long maxOutOfOrderMs = 60_000L;
    private int maxPointsPerTrail = 5_000;
    private int maxPending = 500;
    private long stateTtlMs = 30L * 24 * 3600 * 1000;

    /** 从 classpath 与系统属性加载配置。 */
    public static TrailJobConfig load() {
        TrailJobConfig config = new TrailJobConfig();
        Properties props = new Properties();
        try (InputStream in = TrailJobConfig.class.getClassLoader()
                .getResourceAsStream("flink/trail-job.properties")) {
            if (in != null) {
                props.load(in);
            }
        } catch (Exception e) {
            throw new IllegalStateException("加载 flink/trail-job.properties 失败", e);
        }
        for (String name : props.stringPropertyNames()) {
            String value = System.getProperty(name, props.getProperty(name));
            config.apply(name, value);
        }
        for (String name : System.getProperties().stringPropertyNames()) {
            if (name.startsWith("trail.")) {
                config.apply(name, System.getProperty(name));
            }
        }
        return config;
    }

    private void apply(String name, String value) {
        if (value == null) {
            return;
        }
        switch (name) {
            case "trail.job.name": jobName = value; break;
            case "trail.job.version": jobVersion = value; break;
            case "trail.parallelism": parallelism = Integer.parseInt(value); break;
            case "trail.checkpoint.interval-ms": checkpointIntervalMs = Long.parseLong(value); break;
            case "trail.checkpoint.timeout-ms": checkpointTimeoutMs = Long.parseLong(value); break;
            case "trail.checkpoint.min-pause-ms": checkpointMinPauseMs = Long.parseLong(value); break;
            case "trail.rocksdb.enabled": rocksdbEnabled = Boolean.parseBoolean(value); break;
            case "trail.checkpoint.storage": checkpointStorage = value; break;
            case "trail.kafka.bootstrap": kafkaBootstrapServers = value; break;
            case "trail.kafka.topics":
                List<String> topics = new ArrayList<>();
                for (String topic : value.split(",")) {
                    if (!topic.trim().isEmpty()) {
                        topics.add(topic.trim());
                    }
                }
                kafkaInputTopics = topics;
                break;
            case "trail.kafka.group-id": kafkaGroupId = value; break;
            case "trail.kafka.start-from": kafkaStartFrom = value; break;
            case "trail.kafka.dictionary-topic": kafkaDictionaryTopic = value; break;
            case "trail.redis.uri": redisUri = value; break;
            case "trail.redis.key-prefix": redisLiveKeyPrefix = value; break;
            case "trail.redis.ttl-seconds": redisLiveTtlSeconds = Long.parseLong(value); break;
            case "trail.redis.max-retry": redisSinkMaxRetry = Integer.parseInt(value); break;
            case "trail.gauss.url": gaussUrl = value; break;
            case "trail.gauss.username": gaussUsername = value; break;
            case "trail.gauss.password": gaussPassword = value; break;
            case "trail.gauss.schema": gaussSchema = value; break;
            case "trail.gauss.latest-table": gaussLatestTable = value; break;
            case "trail.gauss.version-table": gaussVersionTable = value; break;
            case "trail.gauss.outbox-table": gaussOutboxTable = value; break;
            case "trail.gauss.dlq-table": gaussDlqTable = value; break;
            case "trail.gauss.write-latest": gaussWriteLatest = Boolean.parseBoolean(value); break;
            case "trail.gauss.write-version": gaussWriteVersion = Boolean.parseBoolean(value); break;
            case "trail.gauss.write-outbox": gaussWriteOutbox = Boolean.parseBoolean(value); break;
            case "trail.gauss.auto-create": gaussAutoCreate = Boolean.parseBoolean(value); break;
            case "trail.dlq.enabled": dlqEnabled = Boolean.parseBoolean(value); break;
            case "trail.version-topic": trailVersionTopic = value; break;
            case "trail.dlq.topic": kafkaDlqTopic = value; break;
            case "trail.pending-retry-ms": pendingRetryMs = Long.parseLong(value); break;
            case "trail.idle-close-ms": idleCloseMs = Long.parseLong(value); break;
            case "trail.watermark.out-of-orderness-ms": watermarkOutOfOrdernessMs = Long.parseLong(value); break;
            case "trail.watermark.idleness-ms": watermarkIdlenessMs = Long.parseLong(value); break;
            case "trail.max-out-of-order-ms": maxOutOfOrderMs = Long.parseLong(value); break;
            case "trail.max-points-per-trail": maxPointsPerTrail = Integer.parseInt(value); break;
            case "trail.max-pending": maxPending = Integer.parseInt(value); break;
            case "trail.state-ttl-ms": stateTtlMs = Long.parseLong(value); break;
            default:
                break;
        }
    }

    public void validate() {
        require(kafkaBootstrapServers, "trail.kafka.bootstrap");
        require(kafkaGroupId, "trail.kafka.group-id");
        if (kafkaInputTopics == null || kafkaInputTopics.isEmpty()) {
            throw new IllegalArgumentException("trail.kafka.topics 不能为空");
        }
        require(redisUri, "trail.redis.uri");
        require(gaussUrl, "trail.gauss.url");
        require(gaussUsername, "trail.gauss.username");
        require(gaussPassword, "trail.gauss.password");
        if (parallelism < 1) {
            throw new IllegalArgumentException("parallelism 必须 >= 1");
        }
        if (rocksdbEnabled && (checkpointStorage == null || checkpointStorage.trim().isEmpty())) {
            throw new IllegalArgumentException("开启 RocksDB 时必须配置 checkpointStorage");
        }
    }

    private void require(String value, String name) {
        if (value == null || value.trim().isEmpty()) {
            throw new IllegalArgumentException("缺少必填配置: " + name);
        }
    }

    public static String maskRedisUri(String uri) {
        if (uri == null) {
            return "";
        }
        return uri.replaceAll("(redis://[^:]*:)[^@]*@", "$1***@");
    }

    public String latestTable() {
        return gaussSchema + "." + gaussLatestTable;
    }

    public String versionTable() {
        return gaussSchema + "." + gaussVersionTable;
    }

    public String outboxTable() {
        return gaussSchema + "." + gaussOutboxTable;
    }

    public String dlqTable() {
        return gaussSchema + "." + gaussDlqTable;
    }
}

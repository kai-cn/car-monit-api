package com.ruoyi.base.flink.config;

import lombok.Getter;
import lombok.Setter;
import lombok.extern.slf4j.Slf4j;

import java.io.InputStream;
import java.io.Serializable;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.Properties;

/**
 * Flink 轨迹作业配置。
 *
 * <p>优先级：classpath 默认值 &lt; --config 文件 &lt; --key value &lt; TRAIL_JOB_* 环境变量。</p>
 */
@Slf4j
@Getter
@Setter
public class TrailJobConfig implements Serializable {

    private static final long serialVersionUID = 1L;
    public static final String DEFAULT_RESOURCE = "/flink/trail-job.properties";

    private String jobName = "car-monit-vehicle-trail-job";
    private int parallelism = 0;
    private long checkpointIntervalMs = 60_000L;
    private long checkpointTimeoutMs = 600_000L;
    private long checkpointMinPauseMs = 30_000L;
    private String checkpointStorage = "";
    private boolean rocksdbEnabled = true;
    private int restartMaxAttempts = 3;
    private long restartDelayMs = 10_000L;

    private long watermarkOutOfOrdernessMs = 60_000L;
    private long watermarkIdlenessMs = 60_000L;
    private int trailGapDays = 7;
    private int trailStateTtlDays = 30;
    private int dedupStateTtlDays = 7;
    private long pendingRetryMs = 60_000L;
    private int pendingMaxSize = 500;
    private int pendingMaxRetry = 5;
    private long lateToleranceMs = 60_000L;
    private int maxPointsPerTrail = 5_000;
    private long maxFutureSkewMs = 300_000L;
    private long idleCloseMs = 12L * 60L * 60L * 1000L;
    private boolean includePlateColorInKey = false;

    private String kafkaBootstrapServers = "127.0.0.1:9092";
    private List<String> kafkaInputTopics = new ArrayList<>(Arrays.asList("device-raw-data"));
    private String kafkaGroupId = "car-monit-flink-trail";
    private String kafkaStartFrom = "committed";
    private String kafkaDictionaryTopic = "";
    private String kafkaSecurityProtocol = "";
    private String kafkaSaslMechanism = "";
    private String kafkaSaslJaasConfig = "";

    private String redisUri = "redis://127.0.0.1:6379/0";
    private List<String> redisDictionaryKeys = new ArrayList<>(
            Arrays.asList("dev_post", "gantry_ip", "station_ip"));
    private long redisDictionaryRefreshMs = 600_000L;
    private String redisLiveKeyPrefix = "trail:realtime:";
    private long redisLiveTtlSeconds = 604_800L;
    private int redisSinkMaxRetry = 3;

    private String gaussUrl = "";
    private String gaussUsername = "";
    private String gaussPassword = "";
    private String gaussDriver = "org.postgresql.Driver";
    private String gaussSchema = "jl_data01";
    private String gaussLatestTable = "zdata_trail_fitting";
    private String gaussVersionTable = "zdata_trail_fitting_version";
    private boolean gaussWriteLatest = true;
    private boolean gaussWriteVersion = true;
    private boolean gaussWriteOpenTrails = false;
    private boolean gaussWriteOutbox = true;
    private boolean gaussAutoCreate = true;
    private String gaussOutboxTable = "search_sync_outbox";
    private String gaussSinkDlqTable = "flink_trail_sink_dlq";
    private int gaussBatchSize = 500;
    private long gaussFlushIntervalMs = 5_000L;

    private boolean dlqEnabled = true;
    private String dlqParseTopic = "trail-parse-dlq";
    private String dlqInvalidTopic = "trail-invalid-dlq";
    private String dlqConflictTopic = "trail-duplicate-conflict";
    private String dlqOverflowTopic = "trail-overflow-dlq";
    private String dlqLateTopic = "trail-late-events";
    private String trailVersionTopic = "trail-version-events";
    private boolean serviceAreaSourceEnabled = false;

    public static TrailJobConfig load(String[] args) {
        Properties props = new Properties();
        InputStream in = TrailJobConfig.class.getResourceAsStream(DEFAULT_RESOURCE);
        if (in != null) {
            try {
                props.load(in);
            } catch (Exception e) {
                throw new IllegalStateException("读取默认配置失败: " + DEFAULT_RESOURCE, e);
            } finally {
                try {
                    in.close();
                } catch (Exception ignore) {
                    // ignore
                }
            }
        }

        String external = System.getenv("TRAIL_JOB_CONFIG");
        if (args != null) {
            for (int i = 0; i < args.length; i++) {
                String arg = args[i];
                if ("--config".equals(arg) && i + 1 < args.length) {
                    external = args[++i];
                } else if (arg.startsWith("--config=")) {
                    external = arg.substring("--config=".length());
                }
            }
        }
        if (external != null && !external.trim().isEmpty()) {
            try (InputStream ext = new java.io.FileInputStream(external)) {
                props.load(ext);
                log.info("[Flink配置] 已加载外部配置 {}", external);
            } catch (Exception e) {
                throw new IllegalStateException("读取外部配置失败: " + external, e);
            }
        }

        if (args != null) {
            for (int i = 0; i < args.length; i++) {
                String arg = args[i];
                if (!arg.startsWith("--") || arg.startsWith("--config")) {
                    continue;
                }
                int eq = arg.indexOf('=');
                if (eq > 2) {
                    props.setProperty(arg.substring(2, eq), arg.substring(eq + 1));
                } else if (i + 1 < args.length) {
                    props.setProperty(arg.substring(2), args[++i]);
                }
            }
        }
        applyEnvironmentOverrides(props);

        TrailJobConfig c = new TrailJobConfig();
        c.jobName = str(props, "trail.job.name", c.jobName);
        c.parallelism = integer(props, "trail.job.parallelism", c.parallelism);
        c.checkpointIntervalMs = longValue(props, "trail.job.checkpoint.interval-ms", c.checkpointIntervalMs);
        c.checkpointTimeoutMs = longValue(props, "trail.job.checkpoint.timeout-ms", c.checkpointTimeoutMs);
        c.checkpointMinPauseMs = longValue(props, "trail.job.checkpoint.min-pause-ms", c.checkpointMinPauseMs);
        c.checkpointStorage = str(props, "trail.job.checkpoint.storage", c.checkpointStorage);
        c.rocksdbEnabled = bool(props, "trail.job.checkpoint.rocksdb", c.rocksdbEnabled);
        c.restartMaxAttempts = integer(props, "trail.job.restart.max-attempts", c.restartMaxAttempts);
        c.restartDelayMs = longValue(props, "trail.job.restart.delay-ms", c.restartDelayMs);

        c.watermarkOutOfOrdernessMs = longValue(props, "trail.job.watermark.out-of-orderness-ms",
                c.watermarkOutOfOrdernessMs);
        c.watermarkIdlenessMs = longValue(props, "trail.job.watermark.idleness-ms", c.watermarkIdlenessMs);
        c.trailGapDays = integer(props, "trail.job.trail.gap-days", c.trailGapDays);
        c.trailStateTtlDays = integer(props, "trail.job.trail.state-ttl-days", c.trailStateTtlDays);
        c.dedupStateTtlDays = integer(props, "trail.job.trail.dedup-ttl-days", c.dedupStateTtlDays);
        c.pendingRetryMs = longValue(props, "trail.job.trail.pending-retry-ms", c.pendingRetryMs);
        c.pendingMaxSize = integer(props, "trail.job.trail.pending-max-size", c.pendingMaxSize);
        c.pendingMaxRetry = integer(props, "trail.job.trail.pending-max-retry", c.pendingMaxRetry);
        c.lateToleranceMs = longValue(props, "trail.job.trail.late-tolerance-ms", c.lateToleranceMs);
        c.maxPointsPerTrail = integer(props, "trail.job.trail.max-points-per-trail", c.maxPointsPerTrail);
        c.maxFutureSkewMs = longValue(props, "trail.job.trail.max-future-skew-ms", c.maxFutureSkewMs);
        c.idleCloseMs = longValue(props, "trail.job.trail.idle-close-ms", c.idleCloseMs);
        c.includePlateColorInKey = bool(props, "trail.job.trail.include-plate-color-in-key",
                c.includePlateColorInKey);

        c.kafkaBootstrapServers = str(props, "trail.job.kafka.bootstrap-servers", c.kafkaBootstrapServers);
        c.kafkaInputTopics = list(props, "trail.job.kafka.input-topics", c.kafkaInputTopics);
        c.kafkaGroupId = str(props, "trail.job.kafka.group-id", c.kafkaGroupId);
        c.kafkaStartFrom = str(props, "trail.job.kafka.start-from", c.kafkaStartFrom);
        c.kafkaDictionaryTopic = str(props, "trail.job.kafka.dictionary-topic", c.kafkaDictionaryTopic);
        c.kafkaSecurityProtocol = str(props, "trail.job.kafka.security-protocol", c.kafkaSecurityProtocol);
        c.kafkaSaslMechanism = str(props, "trail.job.kafka.sasl-mechanism", c.kafkaSaslMechanism);
        c.kafkaSaslJaasConfig = str(props, "trail.job.kafka.sasl-jaas-config", c.kafkaSaslJaasConfig);

        c.redisUri = str(props, "trail.job.redis.uri", c.redisUri);
        c.redisDictionaryKeys = list(props, "trail.job.redis.dictionary-keys", c.redisDictionaryKeys);
        c.redisDictionaryRefreshMs = longValue(props, "trail.job.redis.dictionary-refresh-ms",
                c.redisDictionaryRefreshMs);
        c.redisLiveKeyPrefix = str(props, "trail.job.redis.live-key-prefix", c.redisLiveKeyPrefix);
        c.redisLiveTtlSeconds = longValue(props, "trail.job.redis.live-ttl-seconds", c.redisLiveTtlSeconds);
        c.redisSinkMaxRetry = integer(props, "trail.job.redis.sink-max-retry", c.redisSinkMaxRetry);

        c.gaussUrl = str(props, "trail.job.gauss.url", c.gaussUrl);
        c.gaussUsername = str(props, "trail.job.gauss.username", c.gaussUsername);
        c.gaussPassword = str(props, "trail.job.gauss.password", c.gaussPassword);
        c.gaussDriver = str(props, "trail.job.gauss.driver", c.gaussDriver);
        c.gaussSchema = str(props, "trail.job.gauss.schema", c.gaussSchema);
        c.gaussLatestTable = str(props, "trail.job.gauss.latest-table", c.gaussLatestTable);
        c.gaussVersionTable = str(props, "trail.job.gauss.version-table", c.gaussVersionTable);
        c.gaussWriteLatest = bool(props, "trail.job.gauss.write-latest", c.gaussWriteLatest);
        c.gaussWriteVersion = bool(props, "trail.job.gauss.write-version", c.gaussWriteVersion);
        c.gaussWriteOpenTrails = bool(props, "trail.job.gauss.write-open-trails", c.gaussWriteOpenTrails);
        c.gaussWriteOutbox = bool(props, "trail.job.gauss.write-outbox", c.gaussWriteOutbox);
        c.gaussAutoCreate = bool(props, "trail.job.gauss.auto-create", c.gaussAutoCreate);
        c.gaussOutboxTable = str(props, "trail.job.gauss.outbox-table", c.gaussOutboxTable);
        c.gaussSinkDlqTable = str(props, "trail.job.gauss.sink-dlq-table", c.gaussSinkDlqTable);
        c.gaussBatchSize = integer(props, "trail.job.gauss.batch-size", c.gaussBatchSize);
        c.gaussFlushIntervalMs = longValue(props, "trail.job.gauss.flush-interval-ms", c.gaussFlushIntervalMs);

        c.dlqEnabled = bool(props, "trail.job.dlq.enabled", c.dlqEnabled);
        c.dlqParseTopic = str(props, "trail.job.dlq.parse-topic", c.dlqParseTopic);
        c.dlqInvalidTopic = str(props, "trail.job.dlq.invalid-topic", c.dlqInvalidTopic);
        c.dlqConflictTopic = str(props, "trail.job.dlq.conflict-topic", c.dlqConflictTopic);
        c.dlqOverflowTopic = str(props, "trail.job.dlq.overflow-topic", c.dlqOverflowTopic);
        c.dlqLateTopic = str(props, "trail.job.dlq.late-topic", c.dlqLateTopic);
        c.trailVersionTopic = str(props, "trail.job.version-topic", c.trailVersionTopic);
        c.serviceAreaSourceEnabled = bool(props, "trail.job.source.service-area-enabled",
                c.serviceAreaSourceEnabled);

        c.validate();
        log.info("[Flink配置] job={}, topics={}, group={}, redis={}, gauss={}",
                c.jobName, c.kafkaInputTopics, c.kafkaGroupId,
                maskRedisUri(c.redisUri), mask(c.gaussUrl));
        return c;
    }

    public static String maskRedisUri(String uri) {
        if (uri == null || uri.isEmpty()) {
            return uri;
        }
        int scheme = uri.indexOf("://");
        int at = uri.indexOf('@');
        if (scheme < 0 || at < 0) {
            return uri;
        }
        return uri.substring(0, scheme + 3) + "***@" + uri.substring(at + 1);
    }

    public void validate() {
        if (isBlank(kafkaBootstrapServers)) {
            throw new IllegalArgumentException("trail.job.kafka.bootstrap-servers 不能为空");
        }
        if (kafkaInputTopics == null || kafkaInputTopics.isEmpty()) {
            throw new IllegalArgumentException("trail.job.kafka.input-topics 不能为空");
        }
        if (isBlank(redisUri)) {
            throw new IllegalArgumentException("trail.job.redis.uri 不能为空");
        }
        if ((gaussWriteLatest || gaussWriteVersion) && isBlank(gaussUrl)) {
            throw new IllegalArgumentException("GaussDB 写入已开启但 trail.job.gauss.url 为空");
        }
        if (trailGapDays <= 0 || trailStateTtlDays <= 0 || dedupStateTtlDays <= 0
                || pendingRetryMs <= 0 || idleCloseMs <= 0) {
            throw new IllegalArgumentException("轨迹切分/状态TTL/去重TTL/重试间隔/空闲关闭必须大于 0");
        }
        if (pendingMaxSize <= 0 || maxPointsPerTrail <= 0 || maxFutureSkewMs <= 0) {
            throw new IllegalArgumentException(
                    "pending-max-size / max-points-per-trail / max-future-skew-ms 必须大于 0");
        }
        if (rocksdbEnabled && isBlank(checkpointStorage)) {
            throw new IllegalArgumentException(
                    "启用 RocksDB 时必须配置 trail.job.checkpoint.storage（生产请用 HDFS/对象存储），"
                            + "本地调试可设 trail.job.checkpoint.rocksdb=false");
        }
    }

    public long trailGapMs() {
        return trailGapDays * 24L * 60L * 60L * 1000L;
    }

    public long trailStateTtlMs() {
        return trailStateTtlDays * 24L * 60L * 60L * 1000L;
    }

    public long dedupStateTtlMs() {
        return dedupStateTtlDays * 24L * 60L * 60L * 1000L;
    }

    private static void applyEnvironmentOverrides(Properties props) {
        for (String name : props.stringPropertyNames()) {
            String envName = "TRAIL_JOB_" + name.substring("trail.job.".length())
                    .toUpperCase(Locale.ROOT).replace('.', '_').replace('-', '_');
            String envValue = System.getenv(envName);
            if (envValue != null && !envValue.trim().isEmpty()) {
                props.setProperty(name, envValue);
            }
        }
    }

    private static boolean isBlank(String value) {
        return value == null || value.trim().isEmpty();
    }

    private static String str(Properties props, String key, String defaultValue) {
        String value = props.getProperty(key);
        return value == null ? defaultValue : value.trim();
    }

    private static int integer(Properties props, String key, int defaultValue) {
        String value = props.getProperty(key);
        if (value == null || value.trim().isEmpty()) {
            return defaultValue;
        }
        try {
            return Integer.parseInt(value.trim());
        } catch (NumberFormatException e) {
            throw new IllegalArgumentException("配置 " + key + " 不是整数: " + value, e);
        }
    }

    private static long longValue(Properties props, String key, long defaultValue) {
        String value = props.getProperty(key);
        if (value == null || value.trim().isEmpty()) {
            return defaultValue;
        }
        try {
            return Long.parseLong(value.trim());
        } catch (NumberFormatException e) {
            throw new IllegalArgumentException("配置 " + key + " 不是长整数: " + value, e);
        }
    }

    private static boolean bool(Properties props, String key, boolean defaultValue) {
        String value = props.getProperty(key);
        return value == null || value.trim().isEmpty() ? defaultValue : Boolean.parseBoolean(value.trim());
    }

    private static List<String> list(Properties props, String key, List<String> defaultValue) {
        String value = props.getProperty(key);
        if (value == null || value.trim().isEmpty()) {
            return defaultValue;
        }
        List<String> result = new ArrayList<>();
        for (String item : value.split(",")) {
            if (!item.trim().isEmpty()) {
                result.add(item.trim());
            }
        }
        return result.isEmpty() ? defaultValue : result;
    }

    private static String mask(String url) {
        if (url == null || url.isEmpty()) {
            return "<empty>";
        }
        int idx = url.indexOf('?');
        return idx > 0 ? url.substring(0, idx) : url;
    }
}

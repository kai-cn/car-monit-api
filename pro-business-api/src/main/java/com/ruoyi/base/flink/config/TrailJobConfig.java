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
 * <p>配置来源优先级（后者覆盖前者）：</p>
 * <ol>
 *   <li>{@code classpath:/flink/trail-job.properties} 默认值；</li>
 *   <li>命令行 {@code --config /path/to/trail-job.properties}；</li>
 *   <li>命令行 {@code --key value} / {@code --key=value} 单项覆盖；</li>
 *   <li>环境变量，规则见 {@link #applyEnvironmentOverrides(Properties)}。</li>
 * </ol>
 *
 * <p>配置对象本身只包含字符串/数字/布尔值，可安全随算子一起被 Flink 序列化。</p>
 */
@Slf4j
@Getter
@Setter
public class TrailJobConfig implements Serializable {

    private static final long serialVersionUID = 1L;

    public static final String DEFAULT_RESOURCE = "/flink/trail-job.properties";

    // ==================== 作业 ====================

    /** 作业名称 */
    private String jobName = "car-monit-vehicle-trail-job";
    /** 算子默认并行度；<=0 表示使用集群默认值 */
    private int parallelism = 0;
    /** checkpoint 间隔（毫秒） */
    private long checkpointIntervalMs = 60_000L;
    /** checkpoint 超时（毫秒） */
    private long checkpointTimeoutMs = 600_000L;
    /** 两次 checkpoint 最小间隔（毫秒） */
    private long checkpointMinPauseMs = 30_000L;
    /** checkpoint 存储地址；为空则使用 JobManager 内存状态（仅本地调试） */
    private String checkpointStorage = "";
    /** 是否启用 RocksDB 状态后端（生产必须 true） */
    private boolean rocksdbEnabled = true;
    /** 重启策略：最大尝试次数 */
    private int restartMaxAttempts = 3;
    /** 重启策略：每次间隔（毫秒） */
    private long restartDelayMs = 10_000L;

    // ==================== 时间语义 / 轨迹规则 ====================

    /** watermark 乱序容忍（毫秒） */
    private long watermarkOutOfOrdernessMs = 60_000L;
    /** 空闲分区探测（毫秒），避免某个 Kafka 分区无数据导致 watermark 不推进 */
    private long watermarkIdlenessMs = 60_000L;
    /** 轨迹切分阈值（天）：新点与当前轨迹末点严格大于该值则开启新轨迹 */
    private int trailGapDays = 7;
    /** Flink 计算状态 TTL（天） */
    private int trailStateTtlDays = 30;
    /** 去重状态 TTL（天），需覆盖 Kafka 重放窗口 */
    private int dedupStateTtlDays = 7;
    /** 待处理队列重试间隔（毫秒） */
    private long pendingRetryMs = 60_000L;
    /** 单车牌待处理队列最大条数，超出写 overflow DLQ */
    private int pendingMaxSize = 500;
    /** 单条待处理事件最大重试次数 */
    private int pendingMaxRetry = 5;
    /** 乱序容忍窗口：早于当前末点但在此窗口内的点立即插入当前轨迹（毫秒） */
    private long lateToleranceMs = 60_000L;
    /** 单条轨迹最大点数，防止热点车牌把状态撑爆；超出部分写 overflow DLQ */
    private int maxPointsPerTrail = 5_000;
    /**
     * 业务时间允许超出接入时间的最大时钟偏移（毫秒）。超前点会污染轨迹末点，
     * 导致后续正常点全部被判为乱序；默认 5 分钟，越界直接进 DLQ。
     */
    private long maxFutureSkewMs = 300_000L;
    /**
     * 活跃轨迹空闲关闭（毫秒）。长时间无新点后发布 CLOSED 版本并清理状态，
     * 使 GaussDB 历史轨迹及时可见；默认 12 小时。
     */
    private long idleCloseMs = 12L * 60L * 60L * 1000L;
    /** plateKey 是否包含车牌颜色码（业务确认项 D1，默认 false：同车牌不同颜色视为同车） */
    private boolean includePlateColorInKey = false;

    // ==================== Kafka 输入 ====================

    private String kafkaBootstrapServers = "127.0.0.1:9092";
    /** 输入 Topic，逗号分隔；支持标准契约、Debezium CDC、旧 {operationType,data} 信封 */
    private List<String> kafkaInputTopics = new ArrayList<>(Arrays.asList("device-raw-data"));
    private String kafkaGroupId = "car-monit-flink-trail";
    /** earliest / latest / committed */
    private String kafkaStartFrom = "committed";
    /** 字典增量 Topic；为空表示只依赖 Redis 全量快照 */
    private String kafkaDictionaryTopic = "";
    /** Kafka 安全配置，可选：SASL_SSL / SASL_PLAINTEXT / PLAINTEXT */
    private String kafkaSecurityProtocol = "";
    private String kafkaSaslMechanism = "";
    private String kafkaSaslJaasConfig = "";

    // ==================== Redis ====================

    private String redisUri = "redis://127.0.0.1:6379/0";
    /** 字典 key 列表，逗号分隔 */
    private List<String> redisDictionaryKeys = new ArrayList<>(
            Arrays.asList("dev_post", "gantry_ip", "station_ip"));
    /** 字典刷新周期（毫秒） */
    private long redisDictionaryRefreshMs = 600_000L;
    /** 实时轨迹 key 前缀，兼容现有 API/Backend：trail:realtime:{plateKey} */
    private String redisLiveKeyPrefix = "trail:realtime:";
    /** 实时轨迹 TTL（秒），7 天 */
    private long redisLiveTtlSeconds = 604_800L;
    /** 每次写入的有限重试次数 */
    private int redisSinkMaxRetry = 3;

    // ==================== GaussDB ====================

    private String gaussUrl = "";
    private String gaussUsername = "";
    private String gaussPassword = "";
    private String gaussDriver = "org.postgresql.Driver";
    private String gaussSchema = "jl_data01";
    /** 兼容 API 现有查询的 latest 表 */
    private String gaussLatestTable = "zdata_trail_fitting";
    /** 不可变版本表 */
    private String gaussVersionTable = "zdata_trail_fitting_version";
    private boolean gaussWriteLatest = true;
    private boolean gaussWriteVersion = true;
    /**
     * 是否把未关闭轨迹也实时写入 latest 表。默认 false：latest 表按 extime 分区，
     * 每次追加都改分区键会触发行迁移；Redis 已覆盖实时查询，latest 只在轨迹关闭后写。
     */
    private boolean gaussWriteOpenTrails = false;
    /**
     * 是否与 latest 行同事务写 search_sync_outbox，由 API 侧 relay 同步 ES。
     * 关闭时只能依赖 Debezium CDC 兜底。
     */
    private boolean gaussWriteOutbox = true;
    /** Outbox 物理表名（同 schema） */
    private String gaussOutboxTable = "search_sync_outbox";
    /** 落库失败/毒丸版本的数据库 DLQ 表（同 schema） */
    private String gaussSinkDlqTable = "flink_trail_sink_dlq";
    /** 启动时自动建版本表（生产建议由 DBA 执行 DDL 后关闭） */
    private boolean gaussAutoCreate = true;
    private int gaussBatchSize = 500;
    private long gaussFlushIntervalMs = 5_000L;

    // ==================== DLQ ====================

    private boolean dlqEnabled = true;
    private String dlqParseTopic = "trail-parse-dlq";
    private String dlqInvalidTopic = "trail-invalid-dlq";
    private String dlqConflictTopic = "trail-duplicate-conflict";
    private String dlqOverflowTopic = "trail-overflow-dlq";
    private String dlqLateTopic = "trail-late-events";
    /** 轨迹版本事件 Topic，可选；为空则不发 */
    private String trailVersionTopic = "trail-version-events";

    // ==================== 来源 ====================

    /** 服务区抓拍来源尚未提供正式契约，默认关闭（设计 D3） */
    private boolean serviceAreaSourceEnabled = false;

    /** 读取配置；解析失败直接抛异常，避免带病启动。 */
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
            InputStream ext = null;
            try {
                ext = new java.io.FileInputStream(external);
                props.load(ext);
                log.info("[Flink配置] 已加载外部配置 {}", external);
            } catch (Exception e) {
                throw new IllegalStateException("读取外部配置失败: " + external, e);
            } finally {
                if (ext != null) {
                    try {
                        ext.close();
                    } catch (Exception ignore) {
                        // ignore
                    }
                }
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

        TrailJobConfig config = new TrailJobConfig();
        config.jobName = str(props, "trail.job.name", config.jobName);
        config.parallelism = integer(props, "trail.job.parallelism", config.parallelism);
        config.checkpointIntervalMs = longValue(props, "trail.job.checkpoint.interval-ms", config.checkpointIntervalMs);
        config.checkpointTimeoutMs = longValue(props, "trail.job.checkpoint.timeout-ms", config.checkpointTimeoutMs);
        config.checkpointMinPauseMs = longValue(props, "trail.job.checkpoint.min-pause-ms", config.checkpointMinPauseMs);
        config.checkpointStorage = str(props, "trail.job.checkpoint.storage", config.checkpointStorage);
        config.rocksdbEnabled = bool(props, "trail.job.checkpoint.rocksdb", config.rocksdbEnabled);
        config.restartMaxAttempts = integer(props, "trail.job.restart.max-attempts", config.restartMaxAttempts);
        config.restartDelayMs = longValue(props, "trail.job.restart.delay-ms", config.restartDelayMs);

        config.watermarkOutOfOrdernessMs = longValue(props, "trail.job.watermark.out-of-orderness-ms",
                config.watermarkOutOfOrdernessMs);
        config.watermarkIdlenessMs = longValue(props, "trail.job.watermark.idleness-ms", config.watermarkIdlenessMs);
        config.trailGapDays = integer(props, "trail.job.trail.gap-days", config.trailGapDays);
        config.trailStateTtlDays = integer(props, "trail.job.trail.state-ttl-days", config.trailStateTtlDays);
        config.dedupStateTtlDays = integer(props, "trail.job.trail.dedup-ttl-days", config.dedupStateTtlDays);
        config.pendingRetryMs = longValue(props, "trail.job.trail.pending-retry-ms", config.pendingRetryMs);
        config.pendingMaxSize = integer(props, "trail.job.trail.pending-max-size", config.pendingMaxSize);
        config.pendingMaxRetry = integer(props, "trail.job.trail.pending-max-retry", config.pendingMaxRetry);
        config.lateToleranceMs = longValue(props, "trail.job.trail.late-tolerance-ms", config.lateToleranceMs);
        config.maxPointsPerTrail = integer(props, "trail.job.trail.max-points-per-trail", config.maxPointsPerTrail);
        config.maxFutureSkewMs = longValue(props, "trail.job.trail.max-future-skew-ms", config.maxFutureSkewMs);
        config.idleCloseMs = longValue(props, "trail.job.trail.idle-close-ms", config.idleCloseMs);
        config.includePlateColorInKey = bool(props, "trail.job.trail.include-plate-color-in-key",
                config.includePlateColorInKey);

        config.kafkaBootstrapServers = str(props, "trail.job.kafka.bootstrap-servers", config.kafkaBootstrapServers);
        config.kafkaInputTopics = list(props, "trail.job.kafka.input-topics", config.kafkaInputTopics);
        config.kafkaGroupId = str(props, "trail.job.kafka.group-id", config.kafkaGroupId);
        config.kafkaStartFrom = str(props, "trail.job.kafka.start-from", config.kafkaStartFrom);
        config.kafkaDictionaryTopic = str(props, "trail.job.kafka.dictionary-topic", config.kafkaDictionaryTopic);
        config.kafkaSecurityProtocol = str(props, "trail.job.kafka.security-protocol", config.kafkaSecurityProtocol);
        config.kafkaSaslMechanism = str(props, "trail.job.kafka.sasl-mechanism", config.kafkaSaslMechanism);
        config.kafkaSaslJaasConfig = str(props, "trail.job.kafka.sasl-jaas-config", config.kafkaSaslJaasConfig);

        config.redisUri = str(props, "trail.job.redis.uri", config.redisUri);
        config.redisDictionaryKeys = list(props, "trail.job.redis.dictionary-keys", config.redisDictionaryKeys);
        config.redisDictionaryRefreshMs = longValue(props, "trail.job.redis.dictionary-refresh-ms",
                config.redisDictionaryRefreshMs);
        config.redisLiveKeyPrefix = str(props, "trail.job.redis.live-key-prefix", config.redisLiveKeyPrefix);
        config.redisLiveTtlSeconds = longValue(props, "trail.job.redis.live-ttl-seconds", config.redisLiveTtlSeconds);
        config.redisSinkMaxRetry = integer(props, "trail.job.redis.sink-max-retry", config.redisSinkMaxRetry);

        config.gaussUrl = str(props, "trail.job.gauss.url", config.gaussUrl);
        config.gaussUsername = str(props, "trail.job.gauss.username", config.gaussUsername);
        config.gaussPassword = str(props, "trail.job.gauss.password", config.gaussPassword);
        config.gaussDriver = str(props, "trail.job.gauss.driver", config.gaussDriver);
        config.gaussSchema = str(props, "trail.job.gauss.schema", config.gaussSchema);
        config.gaussLatestTable = str(props, "trail.job.gauss.latest-table", config.gaussLatestTable);
        config.gaussVersionTable = str(props, "trail.job.gauss.version-table", config.gaussVersionTable);
        config.gaussWriteLatest = bool(props, "trail.job.gauss.write-latest", config.gaussWriteLatest);
        config.gaussWriteVersion = bool(props, "trail.job.gauss.write-version", config.gaussWriteVersion);
        config.gaussWriteOpenTrails = bool(props, "trail.job.gauss.write-open-trails",
                config.gaussWriteOpenTrails);
        config.gaussWriteOutbox = bool(props, "trail.job.gauss.write-outbox", config.gaussWriteOutbox);
        config.gaussOutboxTable = str(props, "trail.job.gauss.outbox-table", config.gaussOutboxTable);
        config.gaussSinkDlqTable = str(props, "trail.job.gauss.sink-dlq-table", config.gaussSinkDlqTable);
        config.gaussAutoCreate = bool(props, "trail.job.gauss.auto-create", config.gaussAutoCreate);
        config.gaussBatchSize = integer(props, "trail.job.gauss.batch-size", config.gaussBatchSize);
        config.gaussFlushIntervalMs = longValue(props, "trail.job.gauss.flush-interval-ms", config.gaussFlushIntervalMs);

        config.dlqEnabled = bool(props, "trail.job.dlq.enabled", config.dlqEnabled);
        config.dlqParseTopic = str(props, "trail.job.dlq.parse-topic", config.dlqParseTopic);
        config.dlqInvalidTopic = str(props, "trail.job.dlq.invalid-topic", config.dlqInvalidTopic);
        config.dlqConflictTopic = str(props, "trail.job.dlq.conflict-topic", config.dlqConflictTopic);
        config.dlqOverflowTopic = str(props, "trail.job.dlq.overflow-topic", config.dlqOverflowTopic);
        config.dlqLateTopic = str(props, "trail.job.dlq.late-topic", config.dlqLateTopic);
        config.trailVersionTopic = str(props, "trail.job.version-topic", config.trailVersionTopic);

        config.serviceAreaSourceEnabled = bool(props, "trail.job.source.service-area-enabled",
                config.serviceAreaSourceEnabled);

        config.validate();
        log.info("[Flink配置] 作业={}, topics={}, group={}, redis={}, gauss={}",
                config.jobName, config.kafkaInputTopics, config.kafkaGroupId,
                maskRedisUri(config.redisUri), mask(config.gaussUrl));
        return config;
    }

    /** 日志脱敏：redis://:password@host -> redis://***@host */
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

    /** 关键项校验：宁可启动失败，也不要静默丢数据。 */
    public void validate() {
        if (kafkaBootstrapServers == null || kafkaBootstrapServers.trim().isEmpty()) {
            throw new IllegalArgumentException("trail.job.kafka.bootstrap-servers 不能为空");
        }
        if (kafkaInputTopics == null || kafkaInputTopics.isEmpty()) {
            throw new IllegalArgumentException("trail.job.kafka.input-topics 不能为空");
        }
        if (redisUri == null || redisUri.trim().isEmpty()) {
            throw new IllegalArgumentException("trail.job.redis.uri 不能为空");
        }
        if ((gaussWriteLatest || gaussWriteVersion)
                && (gaussUrl == null || gaussUrl.trim().isEmpty())) {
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
        if (rocksdbEnabled && (checkpointStorage == null || checkpointStorage.trim().isEmpty())) {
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

    /** 环境变量覆盖：trail.job.kafka.bootstrap-servers -> TRAIL_JOB_KAFKA_BOOTSTRAP_SERVERS */
    private static void applyEnvironmentOverrides(Properties props) {
        for (String name : props.stringPropertyNames()) {
            String envName = "TRAIL_JOB_" + name.substring("trail.job.".length())
                    .toUpperCase(Locale.ROOT)
                    .replace('.', '_')
                    .replace('-', '_');
            String envValue = System.getenv(envName);
            if (envValue != null && !envValue.trim().isEmpty()) {
                props.setProperty(name, envValue);
            }
        }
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

package com.ruoyi.flink.archive;

import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;
import java.io.Serializable;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;

/**
 * 归档作业配置。
 *
 * <p>全部从 {@code --key value} 或环境变量注入，不读 Spring 配置——Flink 作业运行在
 * TaskManager 里，没有 Spring 容器。默认值面向本地/测试，生产必须显式覆盖
 * {@code kafka.bootstrap}、{@code catalog.uri}、{@code catalog.warehouse} 与密钥。
 *
 * @author A-流
 * @since T-05
 */
public final class ArchiveConfig implements Serializable {

    private static final long serialVersionUID = 1L;

    /** Kafka bootstrap。 */
    public final String kafkaBootstrap;

    /** 原始主题。 */
    public final String kafkaTopic;

    /** 消费组。 */
    public final String kafkaGroup;

    /** 位点重置策略：earliest/latest（仅首次启动生效，之后以 Iceberg 快照为准）。 */
    public final String kafkaOffsetReset;

    /** Catalog 类型：rest / hadoop / jdbc / in-memory。 */
    public final String catalogType;

    /** Catalog URI。 */
    public final String catalogUri;

    /** Warehouse 路径。 */
    public final String catalogWarehouse;

    /** Catalog 名称。 */
    public final String catalogName;

    /** 额外 catalog 属性（如 REST 的 token、S3 的 endpoint）。 */
    public final Map<String, String> catalogProperties;

    /** 来源注册表路径。 */
    public final String registryPath;

    /** 归档来源标记：KAFKA / REPAIR。 */
    public final String archiveSource;

    /** AES 密钥表。 */
    public final Map<String, String> aesKeys;

    /** AES 活跃版本。 */
    public final String aesActiveKey;

    /** 车牌 HMAC 密钥表。 */
    public final Map<String, String> plateKeys;

    /** 车牌活跃版本。 */
    public final String plateActiveKey;

    /** payload 模式：aesgcm / none。 */
    public final String payloadMode;

    /** 严格哈希：payloadHash 不一致视为错误。 */
    public final boolean strictHash;

    /** 目标文件大小。 */
    public final long targetFileSizeBytes;

    /** checkpoint 间隔（毫秒）。 */
    public final long checkpointIntervalMs;

    /** 去重缓存 TTL（秒）。 */
    public final long dedupeTtlSeconds;

    /** 去重缓存最大条目。 */
    public final long dedupeMaxEntries;

    /**
     * 单个 subtask 在两次提交之间最多缓存的行数。
     *
     * <p>只靠 checkpoint 间隔来控制缓冲，在高速率下会把 TaskManager 堆吃满：
     * 实测 3000 条/s、30s 间隔、2 并行度时 sink 缓冲约 9 万行，Parquet 压缩器再要一块，
     * 直接 OOM 触发作业重启，重启又带来 26% 的重复行。这里加一道行数上限兜底。
     */
    public final long maxBufferRows;

    /** 最大事件年龄（天），超过进 DLQ。 */
    public final int maxEventAgeDays;

    /** 允许的未来时钟偏移（秒）。 */
    public final int maxFutureSkewSeconds;

    private ArchiveConfig(Map<String, String> raw) {
        this.kafkaBootstrap = get(raw, "kafka.bootstrap", "localhost:9092");
        this.kafkaTopic = get(raw, "kafka.topic", "traffic.raw.v1");
        this.kafkaGroup = get(raw, "kafka.group", "flink-trail-archive-v1");
        this.kafkaOffsetReset = get(raw, "kafka.offset-reset", "earliest");
        this.catalogType = get(raw, "catalog.type", "in-memory");
        this.catalogUri = get(raw, "catalog.uri", "");
        this.catalogWarehouse = get(raw, "catalog.warehouse", "");
        this.catalogName = get(raw, "catalog.name", "lake");
        this.catalogProperties = parseMap(get(raw, "catalog.properties", "{}"));
        this.registryPath = get(raw, "registry.path",
                "docs/unified-platform/appendix/D-来源注册表.json");
        this.archiveSource = get(raw, "archive.source", ArchiveModule.SOURCE_KAFKA);
        this.aesKeys = parseMap(get(raw, "crypto.aes.keys", "{}"));
        this.aesActiveKey = get(raw, "crypto.aes.active", "");
        this.plateKeys = parseMap(get(raw, "crypto.plate.keys", "{}"));
        this.plateActiveKey = get(raw, "crypto.plate.active", "");
        this.payloadMode = get(raw, "crypto.payload.mode", "aesgcm");
        this.strictHash = Boolean.parseBoolean(get(raw, "contract.strict-hash", "true"));
        this.targetFileSizeBytes = Long.parseLong(
                get(raw, "write.target-file-size-bytes", "268435456"));
        this.checkpointIntervalMs = Long.parseLong(
                get(raw, "checkpoint.interval-ms", "60000"));
        this.dedupeTtlSeconds = Long.parseLong(get(raw, "dedupe.ttl-seconds", "259200"));
        this.dedupeMaxEntries = Long.parseLong(
                get(raw, "dedupe.max-entries", "2000000"));
        this.maxBufferRows = Long.parseLong(
                get(raw, "write.max-buffer-rows", "40000"));
        this.maxEventAgeDays = Integer.parseInt(get(raw, "dq.max-event-age-days", "7"));
        this.maxFutureSkewSeconds = Integer.parseInt(
                get(raw, "dq.max-future-skew-seconds", "300"));
    }

    /**
     * 从键值对构造。
     *
     * @param raw 配置项（点号分隔）
     * @return 配置
     */
    public static ArchiveConfig from(Map<String, String> raw) {
        return new ArchiveConfig(raw == null ? Collections.<String, String>emptyMap() : raw);
    }

    /**
     * 校验生产必填项。
     *
     * @throws IllegalArgumentException 缺项
     */
    public void validate() {
        if (!ArchiveModule.SOURCE_KAFKA.equals(archiveSource)
                && !ArchiveModule.SOURCE_REPAIR.equals(archiveSource)) {
            throw new IllegalArgumentException(
                    "archive.source 只能是 KAFKA 或 REPAIR，实际 " + archiveSource);
        }
        if ("aesgcm".equals(payloadMode)) {
            if (aesActiveKey == null || aesActiveKey.isEmpty()
                    || !aesKeys.containsKey(aesActiveKey)) {
                throw new IllegalArgumentException(
                        "aesgcm 模式必须配置 crypto.aes.active 且存在于 crypto.aes.keys");
            }
        }
        if (!"in-memory".equals(catalogType) && "hadoop".equals(catalogType)
                && (catalogWarehouse == null || catalogWarehouse.isEmpty())) {
            throw new IllegalArgumentException("hadoop catalog 必须配置 catalog.warehouse");
        }
    }

    /**
     * 构造 PII 保护器。
     *
     * @return 保护器
     */
    public PiiProtector protector() {
        if ("none".equals(payloadMode)) {
            return new PiiProtector(null, 0,
                    plateKeys.isEmpty() ? null : PiiProtector.decodeKey(
                            plateKeys.get(plateActiveKey), 16),
                    plateActiveKey);
        }
        return PiiProtector.fromKeys(aesKeys, aesActiveKey, plateKeys, plateActiveKey);
    }

    private static String get(Map<String, String> raw, String key, String fallback) {
        String value = raw.get(key);
        if (value == null || value.trim().isEmpty()) {
            return fallback;
        }
        return value.trim();
    }

    private static Map<String, String> parseMap(String json) {
        Map<String, String> result = new HashMap<String, String>();
        if (json == null || json.trim().isEmpty()) {
            return result;
        }
        JsonValue value = JsonParser.parse(json);
        if (!value.isObject()) {
            throw new IllegalArgumentException("期望 JSON 对象: " + json);
        }
        for (Map.Entry<String, JsonValue> entry : value.asObject().entrySet()) {
            JsonValue item = entry.getValue();
            result.put(entry.getKey(), item.isString() ? item.asString() : item.toString());
        }
        return result;
    }
}

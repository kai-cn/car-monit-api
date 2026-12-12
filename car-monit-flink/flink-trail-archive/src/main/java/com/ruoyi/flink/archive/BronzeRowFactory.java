package com.ruoyi.flink.archive;

import com.ruoyi.contract.hash.PayloadHasher;
import com.ruoyi.contract.jcs.Jcs;
import com.ruoyi.contract.jcs.JcsException;
import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;
import com.ruoyi.contract.validate.EventValidator;
import com.ruoyi.contract.validate.Issue;
import com.ruoyi.contract.validate.SourceRegistry;
import com.ruoyi.contract.validate.SourceSpec;
import java.io.Serializable;
import java.time.Clock;
import java.time.Instant;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.List;

/**
 * 事件 → Bronze 行。纯函数、无 IO，便于逐条断言。
 *
 * <p><b>与 Python 基座逐字段对齐</b>（{@code lakehouse/normalize.py}）：
 * {@code dedupe_key} 三条规则、{@code version_quality}、业务日按来源时区切、
 * payload 加密、车牌令牌化、墓碑标记。差异只有一处：payload 明文用 JCS 规范化
 * 而不是 orjson 插入序——密文字节因此不同，但解密后的 JSON 语义等价。
 *
 * <p><b>刻意不做的事</b>：不清洗 payload（Bronze 保真，清洗在 Silver）；
 * 不判断重复（由去重状态判定后传入 {@code duplicateOf}）。
 *
 * @author A-流
 * @since T-05
 */
public final class BronzeRowFactory implements Serializable {

    private static final long serialVersionUID = 1L;

    private static final DateTimeFormatter LOCAL_FORMAT =
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");

    private final SourceRegistry registry;

    private final EventValidator validator;

    private final PiiProtector protector;

    private final Ulid ulid;

    private final String archiveSource;

    private final boolean strictHash;

    private final int maxFutureSkewSeconds;

    private final Clock clock;

    /**
     * @param registry           来源注册表
     * @param protector          PII 保护器
     * @param ulid               ingest_id 生成器
     * @param archiveSource      KAFKA / REPAIR
     * @param strictHash         payloadHash 不一致是否拒绝
     * @param maxFutureSkewSeconds 允许的未来时钟偏移
     * @param clock              平台时钟
     */
    public BronzeRowFactory(SourceRegistry registry,
                            PiiProtector protector,
                            Ulid ulid,
                            String archiveSource,
                            boolean strictHash,
                            int maxFutureSkewSeconds,
                            Clock clock) {
        this.registry = registry;
        this.validator = new EventValidator(registry, strictHash);
        this.protector = protector;
        this.ulid = ulid;
        this.archiveSource = archiveSource;
        this.strictHash = strictHash;
        this.maxFutureSkewSeconds = maxFutureSkewSeconds;
        this.clock = clock;
    }

    /**
     * 构造一行 Bronze。
     *
     * @param json      Kafka 消息体
     * @param topic     主题
     * @param partition 分区
     * @param offset    位点
     * @return 行
     * @throws ArchiveRejectedException 契约/DQ 拒绝
     */
    public BronzeRow build(String json, String topic, int partition, long offset) {
        JsonValue event;
        try {
            event = JsonParser.parse(json);
        } catch (RuntimeException e) {
            throw new ArchiveRejectedException("S001", "不是合法 JSON: " + e.getMessage());
        }
        if (!event.isObject()) {
            throw new ArchiveRejectedException("S001", "不是 JSON 对象");
        }

        // ---------- 结构必填（S004；Java 侧不装 Draft 2020-12，只查必需字段） ----------
        for (String field : new String[]{"schemaVersion", "eventId", "sourceSystem",
                "sourceEventType", "sourceKey", "operation", "eventTime", "ingestTime",
                "payload"}) {
            JsonValue value = event.get(field);
            if (value == null || value.isNull()) {
                throw new ArchiveRejectedException("S004", "缺少必填字段: " + field);
            }
        }

        String system = requireString(event, "sourceSystem");
        String type = requireString(event, "sourceEventType");
        SourceSpec spec = registry.find(system, type);
        if (spec == null) {
            throw new ArchiveRejectedException("S003",
                    "未注册来源: " + system + "." + type);
        }

        // ---------- 契约五组规则（E/V/T/H/P） ----------
        List<Issue> issues = validator.validate(event);
        for (Issue issue : issues) {
            if (issue.isError()) {
                throw new ArchiveRejectedException(issue.code(), issue.message());
            }
        }

        ZoneId sourceZone = zoneOf(spec.timezone());
        LocalDateTime eventTime = parseTimestamp(requireString(event, "eventTime"), sourceZone);
        LocalDateTime ingestTime = parseTimestamp(requireString(event, "ingestTime"), sourceZone);

        // ---------- DQ-004：未来时间拒绝（防分区爆炸） ----------
        LocalDateTime now = LocalDateTime.ofInstant(clock.instant(), ZoneOffset.UTC);
        if (eventTime.isAfter(now.plusSeconds(maxFutureSkewSeconds))) {
            throw new ArchiveRejectedException("DQ-004",
                    "eventTime 超前于平台时钟: " + eventTime + " > " + now);
        }

        String operation = requireString(event, "operation");
        JsonValue payload = event.get("payload");
        if (!payload.isObject()) {
            throw new ArchiveRejectedException("S004", "payload 必须是对象");
        }
        boolean tombstone = "DELETE".equals(operation);

        // ---------- payloadHash：自带优先，缺了现算；严格模式核对 ----------
        String digest = optionalString(event, "payloadHash");
        String computed = null;
        try {
            computed = PayloadHasher.payloadHash(event);
        } catch (JcsException e) {
            throw new ArchiveRejectedException("H001", "payloadHash 无法计算: " + e.getMessage());
        }
        if (digest == null) {
            digest = computed;
        } else if (strictHash && !digest.equals(computed)) {
            throw new ArchiveRejectedException("H002",
                    "payloadHash 不一致: 信封=" + digest + " 实算=" + computed);
        }

        String eventId = requireString(event, "eventId");
        String sourceKey = requireString(event, "sourceKey");
        String sourceVersion = optionalString(event, "sourceVersion");
        String dedupeKey = buildDedupeKey(eventId, sourceVersion, operation, digest,
                topic, partition, offset);

        BronzeRow row = new BronzeRow();
        row.ingestId = ulid.next();
        row.eventId = eventId;
        row.sourceKey = sourceKey;
        row.sourceVersion = sourceVersion;
        row.versionQuality = sourceVersion == null
                ? "SOURCE_VERSION_UNKNOWN" : "ORDERED";
        row.operation = operation;
        row.dedupeKey = dedupeKey;
        row.payloadHash = digest;
        row.isDuplicate = false;
        row.duplicateOf = null;
        row.sourceSystem = system;
        row.sourceEventType = type;
        row.eventTime = eventTime;
        row.ingestTime = ingestTime;
        row.businessDate = businessDate(eventTime, sourceZone);
        row.kafkaTopic = topic;
        row.kafkaPartition = partition;
        row.kafkaOffset = offset;
        row.rawRef = "bronze://" + topic + "/" + partition + "/" + offset;
        row.schemaVersion = (int) requireNumber(event, "schemaVersion");
        row.payloadCipher = protector.protect(canonicalBytes(tombstone
                ? JsonValue.object(java.util.Collections.<String, JsonValue>emptyMap())
                : payload));
        row.plateToken = protector.plateToken(optionalString(event, "plateGroupKey"));
        String plateRaw = optionalString(event, "plateRaw");
        row.plateRawCipher = plateRaw == null ? null
                : protector.protect(plateRaw.getBytes(java.nio.charset.StandardCharsets.UTF_8));
        row.tombstone = tombstone;
        row.archiveSource = archiveSource;
        row.ingestedAt = now;
        return row;
    }

    /**
     * 02 §12.1 的三条规则，顺序不能换。
     *
     * @param eventId      事件 ID
     * @param sourceVersion 来源版本，可空
     * @param operation    操作
     * @param digest       payloadHash
     * @param topic        主题
     * @param partition    分区
     * @param offset       位点
     * @return dedupe_key
     */
    static String buildDedupeKey(String eventId, String sourceVersion, String operation,
                                 String digest, String topic, int partition, long offset) {
        if (sourceVersion != null) {
            return eventId + "|" + sourceVersion + "|" + operation;
        }
        if (topic != null) {
            return eventId + "|offset:" + topic + ":" + partition + ":" + offset;
        }
        return eventId + "|" + operation + "|" + digest;
    }

    /**
     * 业务日：按来源时区切，不按 UTC。
     *
     * @param eventTimeUtc 事件时间（UTC）
     * @param zone         来源时区
     * @return 业务日
     */
    static LocalDate businessDate(LocalDateTime eventTimeUtc, ZoneId zone) {
        return eventTimeUtc.atZone(ZoneOffset.UTC)
                .withZoneSameInstant(zone)
                .toLocalDate();
    }

    /**
     * 解析时间戳：支持 {@code Z}、偏移量、无时区（按来源时区解释）。
     *
     * @param text 文本
     * @param zone 来源时区
     * @return UTC LocalDateTime
     */
    static LocalDateTime parseTimestamp(String text, ZoneId zone) {
        String value = text.trim();
        try {
            return OffsetDateTime.parse(value, DateTimeFormatter.ISO_OFFSET_DATE_TIME)
                    .atZoneSameInstant(ZoneOffset.UTC)
                    .toLocalDateTime();
        } catch (DateTimeParseException ignored) {
            // 继续尝试无时区
        }
        try {
            return Instant.parse(value).atZone(ZoneOffset.UTC).toLocalDateTime();
        } catch (DateTimeParseException ignored) {
            // 继续
        }
        String normalized = value.replace(' ', 'T');
        try {
            LocalDateTime local = LocalDateTime.parse(normalized,
                    DateTimeFormatter.ISO_LOCAL_DATE_TIME);
            return local.atZone(zone).withZoneSameInstant(ZoneOffset.UTC).toLocalDateTime();
        } catch (DateTimeParseException ignored) {
            // 最后尝试固定格式
        }
        try {
            LocalDateTime local = LocalDateTime.parse(value, LOCAL_FORMAT);
            return local.atZone(zone).withZoneSameInstant(ZoneOffset.UTC).toLocalDateTime();
        } catch (DateTimeParseException e) {
            throw new ArchiveRejectedException("T001", "无法解析时间: " + text);
        }
    }

    private static byte[] canonicalBytes(JsonValue value) {
        return Jcs.canonicalize(value).getBytes(java.nio.charset.StandardCharsets.UTF_8);
    }

    private static ZoneId zoneOf(String timezone) {
        if (timezone == null || timezone.isEmpty()) {
            return ZoneId.of("Asia/Shanghai");
        }
        try {
            return ZoneId.of(timezone);
        } catch (RuntimeException e) {
            throw new ArchiveRejectedException("T006", "非法时区: " + timezone);
        }
    }

    private static String requireString(JsonValue event, String field) {
        JsonValue value = event.get(field);
        if (value == null || !value.isString() || value.asString().isEmpty()) {
            throw new ArchiveRejectedException("S004", "字段必须是非空字符串: " + field);
        }
        return value.asString();
    }

    private static String optionalString(JsonValue event, String field) {
        JsonValue value = event.get(field);
        if (value == null || value.isNull() || !value.isString()) {
            return null;
        }
        String text = value.asString();
        return text == null || text.isEmpty() ? null : text;
    }

    private static long requireNumber(JsonValue event, String field) {
        JsonValue value = event.get(field);
        if (value == null || !value.isNumber()) {
            throw new ArchiveRejectedException("S004", "字段必须是数字: " + field);
        }
        return (long) value.asDouble();
    }
}

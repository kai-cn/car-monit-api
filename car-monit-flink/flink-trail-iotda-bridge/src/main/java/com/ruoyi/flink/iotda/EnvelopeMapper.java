/*
 * @description 契约映射器。把 IoTDA 流转消息翻译成统一契约信封（raw-envelope.v1），
 *              保证下游 Flink 无需感知数据来自真实设备还是模拟器。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.plate.PlateNormalizer;
import com.ruoyi.flink.common.time.TimeSupport;

import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * IoTDA 消息 → 契约信封。
 *
 * <p>本类只做字段搬运与规范化，不做任何业务判断。设计上刻意与
 * {@code flink-trail-simulator} 的 {@code UnifiedProducer.toEnvelopeJson} 保持同构，
 * 这样「真实数据」与「造数数据」在 Kafka 里长得一样，下游无需分支。</p>
 *
 * <h3>关于 payloadHash</h3>
 * <p>契约里 {@code payloadHash} 是可选字段（不在 required 里）。本类<b>不实现</b>它，
 * 理由：跨语言哈希一致性是 T-01（Java 契约运行时）与 T-12（三方对拍）的职责，
 * 在这里再造一份实现会变成「第四方」，正是整合方案 §8 风险 2 明确反对的做法。
 * 等 T-01 落地后，改为调用 {@code unified-contract} 的统一实现即可。</p>
 */
public final class EnvelopeMapper {

    /** 契约里 sourceTopic 的固定值，与 Flink ArchiveJob 的默认消费 topic 一致。 */
    private static final String SOURCE_TOPIC = "traffic.raw.v1";
    private static final String SCHEMA_REF = "traffic-event/1";
    private static final String VERSION_QUALITY = "SOURCE_VERSION_UNKNOWN";

    /**
     * 数据来源标识，写进信封的 {@code sourceSystem}，也是 {@code eventId} 的前缀。
     *
     * <p>必须按实际来源区分：MQTT 直连的数据如果也标成 {@code HUAWEI_IOTDA}，
     * 下游就无法判断「这条是平台转发的还是设备直连的」，溯源与对账都会失真。</p>
     */
    private final String sourceSystem;

    /**
     * 分组键是否带颜色码。
     * false：同号牌不同颜色视为同一辆车。抓拍的颜色识别错误率高于车牌字符识别率，
     * 颜色参与分组会人为拆车——与模拟器的默认口径保持一致。
     */
    private final PlateNormalizer plateNormalizer = new PlateNormalizer(false);

    /** 默认构造：IoTDA 规则引擎转发的数据。 */
    public EnvelopeMapper() {
        this("HUAWEI_IOTDA");
    }

    /**
     * @param sourceSystem 数据来源标识，如 {@code HUAWEI_IOTDA} / {@code MQTT_BROKER}
     */
    public EnvelopeMapper(String sourceSystem) {
        this.sourceSystem = sourceSystem == null || sourceSystem.trim().isEmpty()
                ? "HUAWEI_IOTDA"
                : sourceSystem.trim();
    }

    /**
     * 映射一条消息。
     *
     * @param msg        已解析的 IoTDA 消息
     * @param ingestTime 桥接接收时刻
     * @return 契约信封（可直接 JSON 序列化）
     * @throws MappingException 消息不满足契约要求（无法识别事件类型 / 缺主键 / 缺 payload），
     *                          调用方必须写入 DLQ，不得静默丢弃
     */
    public Map<String, Object> map(IotdaMessage msg, Instant ingestTime) throws MappingException {
        StateType type = msg.resolveStateType();
        if (type == null) {
            throw new MappingException("UNKNOWN_EVENT_TYPE",
                    "无法识别事件类型，service_id=" + msg.serviceId()
                            + "，payload 键=" + msg.payload().keySet());
        }

        Map<String, Object> payload = msg.payload();

        // ---- 主键：契约要求 sourceKey 非空，它是幂等与去重的唯一依据 ----
        String sourceKey = stringOf(payload.get(type.primaryKeyField()));
        if (sourceKey == null || sourceKey.isEmpty()) {
            throw new MappingException("MISSING_SOURCE_KEY",
                    type.code() + " 缺少主键字段 " + type.primaryKeyField()
                            + "，payload 键=" + payload.keySet());
        }

        // ---- 时间：eventTime 优先取 IoTDA 外壳，其次取 payload 里的业务时间 ----
        Instant eventTime = msg.resolveEventTime();
        if (eventTime == null) {
            eventTime = parseBusinessTime(payload.get(type.eventTimeField()));
        }
        if (eventTime == null) {
            throw new MappingException("MISSING_EVENT_TIME",
                    type.code() + " 无法确定事件时间，event_time=" + msg.rawEventTime()
                            + "，业务时间字段=" + type.eventTimeField());
        }
        // 契约 T004：ingestTime 必须 >= eventTime。设备时钟超前时以 eventTime 为准，
        // 否则下游 DQ-004 会判「未来时间」并把整条流水丢掉。
        Instant effectiveIngest = ingestTime;
        if (effectiveIngest == null || effectiveIngest.isBefore(eventTime)) {
            effectiveIngest = eventTime;
        }

        // ---- 车牌 ----
        String plateRaw = stringOf(payload.get(type.plateField()));
        PlateNormalizer.Plate plate = plateNormalizer.parse(plateRaw);
        String plateGroupKey = plate.valid() ? plate.key() : null;

        Map<String, Object> envelope = new LinkedHashMap<>();
        envelope.put("schemaVersion", 1);
        envelope.put("eventId", eventIdPrefix() + ":" + type.code() + ":" + sourceKey);
        // 只有会产生轨迹点的类型才需要 pointUuid，非抓拍点（如入口流水）留空
        envelope.put("pointUuid", type.isCapturePoint() ? sourceKey : null);
        envelope.put("stateType", type.code());
        envelope.put("sourceSystem", sourceSystem);
        envelope.put("sourceTopic", SOURCE_TOPIC);
        envelope.put("sourceEventType", type.code());
        envelope.put("sourceKey", sourceKey);
        envelope.put("sourceVersion", null);
        envelope.put("versionQuality", VERSION_QUALITY);
        envelope.put("operation", "INSERT");
        envelope.put("deviceId", msg.deviceId());
        envelope.put("eventTime", TimeSupport.formatPointTime(eventTime));
        envelope.put("captureTime", TimeSupport.formatPointTime(eventTime));
        envelope.put("ingestTime", TimeSupport.formatPointTime(effectiveIngest));
        envelope.put("sourceTimeZone", TimeSupport.BUSINESS_ZONE.getId());
        envelope.put("plateRaw", plateRaw);
        envelope.put("plateGroupKey", plateGroupKey);
        envelope.put("plateColorCode", plate.colorCode());
        envelope.put("locationCode", resolveLocationCode(type, payload));
        envelope.put("direction", resolveDirection(payload));
        envelope.put("schemaRef", SCHEMA_REF);
        envelope.put("traceId", msg.deviceId() == null ? null : traceIdPrefix() + msg.deviceId());
        envelope.put("payload", payload);
        // 见类注释：payloadHash 交由 T-01 统一实现，此处不产出
        envelope.put("payloadHash", null);
        return envelope;
    }

    /**
     * 按事件类型解析位置编码。
     *
     * <p>统一产出 {@code {prefix}:{code}} 形态。前缀取值必须与 {@code Dictionary.resolve}
     * 的白名单对齐，否则解析不出字典项，下游会退化成「未识别位置」。</p>
     *
     * <h3>为什么每类都要给多个候选</h3>
     * <p>8 类来源来自不同厂商、不同年代的系统，同一语义的字段名各不相同，且并非每类都同时
     * 上报「业务编码」和「IP」。候选顺序一律是「业务编码优先、IP 兜底」：编码不会随设备
     * 更换而变，IP 会。若某类真的只有 IP（省界称重、服务区抓拍就是如此），就用
     * {@code gantryip:}/{@code serviceip:} 前缀——{@code Dictionary} 对这两种前缀走的是
     * IP 索引，能正常命中。</p>
     */
    /**
     * {@code eventId} 的来源前缀。
     *
     * <p>保持 IoTDA 的 {@code IOTDA} 不变（既有数据与下游断言都依赖它），
     * 其他来源取 {@code sourceSystem} 的首段，例如 {@code MQTT_BROKER → MQTT}。</p>
     */
    private String eventIdPrefix() {
        return shortSourceName();
    }

    /** {@code traceId} 前缀，小写形式，例如 {@code iotda-} / {@code mqtt-}。 */
    private String traceIdPrefix() {
        return shortSourceName().toLowerCase() + "-";
    }

    /** {@code HUAWEI_IOTDA → IOTDA}、{@code MQTT_BROKER → MQTT}。 */
    private String shortSourceName() {
        String s = sourceSystem;
        if (s.startsWith("HUAWEI_")) {
            // IoTDA 的既有前缀是 IOTDA 而不是 HUAWEI，保持向后兼容
            return s.substring("HUAWEI_".length());
        }
        int us = s.indexOf('_');
        return us > 0 ? s.substring(0, us) : s;
    }

    private String resolveLocationCode(StateType type, Map<String, Object> payload) {
        switch (type) {
            case GANTRY_CAPTURE:
                return locate(payload, "gantry|gantrycode");
            case PROV_CAPTURE:
                return locate(payload, "gantry|gantryid", "gantry|gantrycode");
            case BORDER_WEIGHING:
                // 省界称重只上报省界名称与 deviceip，没有门架编码；border 前缀在
                // Dictionary 里复用门架编码字典，因此编码缺失时只能退化到 IP 索引。
                return locate(payload, "border|gantrycode", "border|gantryid",
                        "gantryip|deviceip");
            case STATION_CAPTURE:
                return locate(payload, "toll|tollcode");
            case SERVICE_AREA_CAPTURE:
                // 服务区流水同样只有 servicename 与 ipaddress
                return locate(payload, "service|servicecode", "service|serviceareacode",
                        "service|areaid", "serviceip|ipaddress");
            case FEE_RECORD:
                return locate(payload, "gantry|gantryid", "gantry|gantrycode");
            case FEE_STATION_ENTER:
                // 入口流水的站点编码字段是 entollstationid；entollstationhex 在部分版本里
                // 才有，作为次选。
                return locate(payload, "toll|entollstationid", "toll|tollcode",
                        "toll|entollstationhex");
            case FEE_STATION_EXIT:
                // 出口流水同时带入口站（entollstationid）与出口站（extollstationid）。
                // 事件发生在出口站，必须优先取出口站，否则轨迹会回跳到入口。
                return locate(payload, "toll|extollstationid", "toll|tollcode",
                        "toll|extollstationhex", "toll|entollstationid");
            default:
                return null;
        }
    }

    /**
     * 按 {@code "前缀|字段名"} 的顺序依次尝试，命中第一个非空值后拼成 {@code 前缀:值}。
     *
     * @return 全部候选为空时返回 {@code null}（下游保留原码语义，标记未解析）
     */
    private String locate(Map<String, Object> payload, String... prefixKeyPairs) {
        for (String spec : prefixKeyPairs) {
            int bar = spec.indexOf('|');
            String prefix = spec.substring(0, bar);
            String key = spec.substring(bar + 1);
            String v = stringOf(payload.get(key));
            if (v != null && !v.isEmpty()) {
                return prefix + ":" + v;
            }
        }
        return null;
    }

    /**
     * 解析方向。
     *
     * <p>字段在不同来源里叫法不同：门架抓拍用 {@code direction}，收费站抓拍用
     * {@code maindirection}，收费流水用 {@code entryexit}，省界抓拍用
     * {@code headdrivingdirectioncode}。取值语义：0/1 或字符串 true/false，统一转 Boolean。</p>
     */
    private Boolean resolveDirection(Map<String, Object> payload) {
        Object v = payload.get("direction");
        if (v == null) {
            v = payload.get("maindirection");
        }
        if (v == null) {
            v = payload.get("entryexit");
        }
        if (v == null) {
            v = payload.get("headdrivingdirectioncode");
        }
        if (v == null) {
            return null;
        }
        String s = String.valueOf(v).trim();
        if (s.isEmpty()) {
            return null;
        }
        if ("0".equals(s) || "false".equalsIgnoreCase(s)) {
            return Boolean.FALSE;
        }
        if ("1".equals(s) || "true".equalsIgnoreCase(s)) {
            return Boolean.TRUE;
        }
        // 无法判定语义时返回 null，不要猜——猜错会让轨迹方向反向
        return null;
    }

    /** 解析业务时间字段，兼容 "yyyy-MM-dd HH:mm:ss" 与 ISO8601。 */
    private Instant parseBusinessTime(Object raw) {
        String s = stringOf(raw);
        if (s == null || s.isEmpty()) {
            return null;
        }
        return TimeSupport.parse(s);
    }

    private static String stringOf(Object v) {
        if (v == null) {
            return null;
        }
        String s = String.valueOf(v);
        return s.trim().isEmpty() ? null : s.trim();
    }

    /** 映射失败，携带分类原因供 DLQ 记录。 */
    public static final class MappingException extends Exception {
        private static final long serialVersionUID = 1L;

        private final String reasonCode;

        public MappingException(String reasonCode, String message) {
            super(message);
            this.reasonCode = reasonCode;
        }

        public String reasonCode() {
            return reasonCode;
        }
    }
}

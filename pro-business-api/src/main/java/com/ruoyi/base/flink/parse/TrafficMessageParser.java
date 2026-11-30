package com.ruoyi.base.flink.parse;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.mapping.SourceFieldMapping;
import com.ruoyi.base.flink.mapping.SourceMappingRegistry;
import com.ruoyi.base.flink.model.StandardTrafficEvent;
import com.ruoyi.base.flink.model.TrafficOperation;
import com.ruoyi.base.flink.normalize.PlateNormalizer;
import com.ruoyi.base.flink.normalize.TimeNormalizer;
import com.ruoyi.base.flink.util.TrailJsonCodec;
import lombok.Data;
import lombok.extern.slf4j.Slf4j;

import java.io.Serializable;
import java.util.Arrays;
import java.util.List;

/**
 * Kafka 消息解析：一次解析出标准事件或明确的错误码。
 *
 * <p>支持三种契约：</p>
 * <ol>
 *   <li>标准事件（schemaVersion/eventId/stateType/...）；</li>
 *   <li>Debezium CDC（payload.after/before + source.table + op）；</li>
 *   <li>旧接入信封 {@code {operationType, data}}。</li>
 * </ol>
 *
 * <p>解析器不做“兜底伪造车牌”，任何缺车牌/缺业务时间的消息都返回错误，
 * 由 Job 写入 parse/invalid DLQ。</p>
 *
 * <p>Debezium DELETE 若要参与轨迹修正，源表必须设置
 * {@code REPLICA IDENTITY FULL}（或旧信封携带完整 data）；否则 before 只有主键，
 * 拿不到车牌/业务时间，只能进 invalid DLQ。</p>
 */
@Slf4j
public class TrafficMessageParser implements Serializable {

    private static final long serialVersionUID = 1L;

    private static final int MAX_RAW_IN_EVENT = 2000;
    /** 2000-01-01，早于该时间的业务时间视为脏数据 */
    private static final long MIN_VALID_TIME = 946_684_800_000L;

    private static final List<String> GENERIC_PLATE_FIELDS = Arrays.asList(
            "plateNumber", "plateNo", "platenumber", "vehicleplate", "vehiclePlate",
            "envehicleid", "exvehicleid", "vehicleid", "vehicleId", "tailplatenumber");

    private static final List<String> GENERIC_TIME_FIELDS = Arrays.asList(
            "captureTime", "eventTime", "snapshottime", "transtime", "extime", "entime",
            "checkTime", "checktime", "tailcapturetime");

    private static final List<String> GENERIC_ID_FIELDS = Arrays.asList(
            "pointUuid", "eventId", "datauuid", "guid", "big_id", "bigId", "passid", "id");

    private final SourceMappingRegistry registry;
    private final boolean includePlateColorInKey;
    private final long maxFutureSkewMs;

    public TrafficMessageParser(SourceMappingRegistry registry, boolean includePlateColorInKey,
                                long maxFutureSkewMs) {
        this.registry = registry;
        this.includePlateColorInKey = includePlateColorInKey;
        this.maxFutureSkewMs = maxFutureSkewMs;
    }

    @Data
    public static class ParsedMessage {
        private StandardTrafficEvent event;
        private String errorCode;
        private String errorReason;

        public boolean isSuccess() {
            return event != null && errorCode == null;
        }

        public static ParsedMessage ok(StandardTrafficEvent event) {
            ParsedMessage result = new ParsedMessage();
            result.setEvent(event);
            return result;
        }

        public static ParsedMessage error(String code, String reason) {
            ParsedMessage result = new ParsedMessage();
            result.setErrorCode(code);
            result.setErrorReason(reason);
            return result;
        }
    }

    public ParsedMessage parse(String raw, long ingestTime) {
        if (raw == null || raw.trim().isEmpty()) {
            return ParsedMessage.error("EMPTY_MESSAGE", "空消息");
        }
        JSONObject root;
        try {
            root = JSON.parseObject(raw);
        } catch (Exception e) {
            return ParsedMessage.error("JSON_PARSE_ERROR", "JSON 解析失败: " + e.getMessage());
        }
        if (root == null) {
            return ParsedMessage.error("JSON_PARSE_ERROR", "JSON 解析为空");
        }

        if (root.containsKey("payload") && root.get("payload") instanceof JSONObject
                && (((JSONObject) root.get("payload")).containsKey("op")
                || ((JSONObject) root.get("payload")).containsKey("after")
                || ((JSONObject) root.get("payload")).containsKey("before"))) {
            return parseDebezium(root, raw, ingestTime);
        }
        if (root.containsKey("operationType")) {
            return parseLegacy(root, raw, ingestTime);
        }
        return parseStandard(root, raw, ingestTime);
    }

    // ==================== 标准事件 ====================

    private ParsedMessage parseStandard(JSONObject root, String raw, long ingestTime) {
        String stateType = TrailJsonCodec.stripPrefix(root.getString("stateType"));
        String sourceTable = root.getString("sourceTable");
        JSONObject payload = root.get("payload") instanceof JSONObject
                ? root.getJSONObject("payload") : root;
        SourceFieldMapping mapping = registry.resolve(stateType, sourceTable, payload);
        if (mapping == null) {
            return ParsedMessage.error("UNKNOWN_SOURCE",
                    "无法识别来源: stateType=" + stateType + ", sourceTable=" + sourceTable);
        }

        StandardTrafficEvent event = new StandardTrafficEvent();
        event.setSchemaVersion(root.getIntValue("schemaVersion", 1));
        event.setStateType(mapping.getStateType());
        event.setSourceSystem(root.getString("sourceSystem") == null
                ? "STANDARD" : root.getString("sourceSystem"));
        event.setSourceTable(sourceTable == null ? firstTable(mapping) : sourceTable);
        event.setIngestTime(ingestTime);
        event.setRawMessage(truncate(raw));
        event.setStateTypePriority(mapping.getPriority());

        String plateRaw = root.getString("plateRaw");
        if (isBlank(plateRaw)) {
            plateRaw = mapping.extractPlateRaw(payload);
        }
        if (isBlank(plateRaw)) {
            plateRaw = firstGenericString(root, GENERIC_PLATE_FIELDS);
        }

        String sourceKey = root.getString("sourceKey");
        if (isBlank(sourceKey)) {
            sourceKey = mapping.extractSourceKey(payload);
        }
        if (isBlank(sourceKey)) {
            sourceKey = firstGenericString(root, GENERIC_ID_FIELDS);
        }
        if (isBlank(sourceKey)) {
            return ParsedMessage.error("MISSING_SOURCE_KEY", "缺少来源业务主键");
        }
        event.setSourceKey(sourceKey);

        String pointUuid = root.getString("pointUuid");
        event.setPointUuid(isBlank(pointUuid) ? sourceKey : pointUuid);
        event.setEventId(isBlank(root.getString("eventId"))
                ? event.getSourceSystem() + ":" + event.getStateType() + ":" + sourceKey
                : root.getString("eventId"));

        long captureTime = TimeNormalizer.parse(root.get("captureTime"));
        if (captureTime <= 0) {
            captureTime = TimeNormalizer.parse(root.get("eventTime"));
        }
        if (captureTime <= 0) {
            captureTime = mapping.firstTime(payload);
        }
        if (captureTime <= 0) {
            captureTime = firstGenericTime(root);
        }
        if (captureTime <= 0) {
            return ParsedMessage.error("INVALID_CAPTURE_TIME", "缺少或无法解析业务时间");
        }
        String timeError = validateBusinessTime(captureTime, ingestTime);
        if (timeError != null) {
            return ParsedMessage.error("FUTURE_CAPTURE_TIME", timeError);
        }
        event.setCaptureTime(captureTime);

        PlateNormalizer.Result plate = PlateNormalizer.normalize(plateRaw, includePlateColorInKey);
        if (isBlank(plate.getPlateKey())) {
            return ParsedMessage.error("MISSING_PLATE", "缺少车牌号");
        }
        event.setPlateRaw(plate.getPlateRaw());
        event.setPlateCore(plate.getPlateCore());
        event.setPlateColorCode(plate.getPlateColorCode());
        event.setPlateKey(plate.getPlateKey());
        if (!plate.isCoreValid()) {
            event.addQualityFlag("plate_unparsed");
        }

        String locationCode = root.getString("locationCode");
        if (isBlank(locationCode)) {
            locationCode = mapping.extractLocation(payload);
        }
        event.setLocationCode(locationCode);
        event.setLocationId(root.getString("locationId"));
        String operation = root.getString("operation");
        if (isBlank(operation)) {
            operation = root.getString("op");
        }
        event.setOperation(TrafficOperation.fromCode(operation));

        mapping.fillPayload(payload, event.getAttributes());
        copyDimensions(event, payload);
        event.setDirection(parseDirection(root.get("direction"), mapping.extractDirection(payload)));
        return ParsedMessage.ok(event);
    }

    // ==================== Debezium CDC ====================

    private ParsedMessage parseDebezium(JSONObject root, String raw, long ingestTime) {
        JSONObject payload = root.getJSONObject("payload");
        String op = payload.getString("op");
        TrafficOperation operation = TrafficOperation.fromCode(op);
        JSONObject after = payload.getJSONObject("after");
        JSONObject before = payload.getJSONObject("before");
        JSONObject data = after != null ? after : before;
        if (data == null) {
            return ParsedMessage.error("UNKNOWN_FORMAT", "Debezium 消息缺少 after/before");
        }
        JSONObject source = payload.getJSONObject("source");
        String table = source == null ? null : source.getString("table");
        SourceFieldMapping mapping = registry.resolve(null, table, data);
        if (mapping == null) {
            return ParsedMessage.error("UNKNOWN_SOURCE", "无法识别 CDC 来源表: " + table);
        }
        if (!mapping.isEnabled()) {
            return ParsedMessage.error("SOURCE_DISABLED", "来源已禁用: " + mapping.getStateType());
        }

        return parseRow(mapping, table, data, raw, ingestTime, "CDC", operation);
    }

    // ==================== 旧信封 ====================

    private ParsedMessage parseLegacy(JSONObject root, String raw, long ingestTime) {
        String operationType = root.getString("operationType");
        JSONObject data = root.getJSONObject("data");
        if (data == null) {
            Object dataObj = root.get("data");
            if (dataObj instanceof String) {
                try {
                    data = JSON.parseObject(String.valueOf(dataObj));
                } catch (Exception e) {
                    return ParsedMessage.error("JSON_PARSE_ERROR", "旧信封 data 不是合法 JSON");
                }
            }
            if (data == null) {
                // 兼容 {operationType, big_id, platenumber, ...} 平铺写法
                data = new JSONObject();
                data.putAll(root);
            }
        }
        TrafficOperation operation = TrafficOperation.fromCode(operationType);
        SourceFieldMapping mapping = registry.resolve(root.getString("stateType"), null, data);
        if (mapping == null) {
            return ParsedMessage.error("UNKNOWN_SOURCE",
                    "无法识别旧信封来源，缺少 stateType 且字段不足以推断");
        }
        if (!mapping.isEnabled()) {
            return ParsedMessage.error("SOURCE_DISABLED", "来源已禁用: " + mapping.getStateType());
        }
        return parseRow(mapping, firstTable(mapping), data, raw, ingestTime, "LEGACY", operation);
    }

    // ==================== 行 -> 事件 ====================

    private ParsedMessage parseRow(SourceFieldMapping mapping, String table,
                                   JSONObject data, String raw, long ingestTime,
                                   String sourceSystem, TrafficOperation operation) {
        StandardTrafficEvent event = new StandardTrafficEvent();
        event.setStateType(mapping.getStateType());
        event.setSourceSystem(sourceSystem);
        event.setSourceTable(table == null ? firstTable(mapping) : table);
        event.setIngestTime(ingestTime);
        event.setOperation(operation);
        event.setRawMessage(truncate(raw));
        event.setStateTypePriority(mapping.getPriority());

        String sourceKey = mapping.extractSourceKey(data);
        if (isBlank(sourceKey)) {
            sourceKey = firstGenericString(data, GENERIC_ID_FIELDS);
        }
        if (isBlank(sourceKey)) {
            return ParsedMessage.error("MISSING_SOURCE_KEY", "缺少来源业务主键");
        }
        event.setSourceKey(sourceKey);
        event.setPointUuid(sourceKey);
        event.setEventId(sourceSystem + ":" + mapping.getStateType() + ":" + sourceKey);

        long captureTime = mapping.firstTime(data);
        if (captureTime <= 0) {
            captureTime = firstGenericTime(data);
        }
        if (captureTime <= 0) {
            return ParsedMessage.error("INVALID_CAPTURE_TIME", "缺少或无法解析业务时间");
        }
        String timeError = validateBusinessTime(captureTime, ingestTime);
        if (timeError != null) {
            return ParsedMessage.error("FUTURE_CAPTURE_TIME", timeError);
        }
        event.setCaptureTime(captureTime);

        String plateRaw = mapping.extractPlateRaw(data);
        if (isBlank(plateRaw)) {
            plateRaw = firstGenericString(data, GENERIC_PLATE_FIELDS);
        }
        PlateNormalizer.Result plate = PlateNormalizer.normalize(plateRaw, includePlateColorInKey);
        if (isBlank(plate.getPlateKey())) {
            return ParsedMessage.error("MISSING_PLATE", "缺少车牌号");
        }
        event.setPlateRaw(plate.getPlateRaw());
        event.setPlateCore(plate.getPlateCore());
        event.setPlateColorCode(plate.getPlateColorCode());
        event.setPlateKey(plate.getPlateKey());
        if (!plate.isCoreValid()) {
            event.addQualityFlag("plate_unparsed");
        }

        event.setLocationCode(mapping.extractLocation(data));
        event.setDirection(mapping.extractDirection(data));
        mapping.fillPayload(data, event.getAttributes());
        copyDimensions(event, data);
        return ParsedMessage.ok(event);
    }

    private void copyDimensions(StandardTrafficEvent event, JSONObject data) {
        event.setRoadCode(firstNonBlank(data, "roadcode", "roadCode"));
        event.setSectionCode(firstNonBlank(data, "sectioncode", "sectionCode"));
        event.setOrgCode(firstNonBlank(data, "orgcode", "orgCode"));
        event.setPileNo(firstNonBlank(data, "pileno", "pileNo", "pile_no"));
        event.setLon(firstNonBlank(data, "lon", "longitude"));
        event.setLat(firstNonBlank(data, "lat", "latitude"));
    }

    private Boolean parseDirection(Object value, Boolean fallback) {
        if (value == null) {
            return fallback;
        }
        String text = String.valueOf(value).trim();
        if ("true".equalsIgnoreCase(text) || "1".equals(text) || "IN".equalsIgnoreCase(text)) {
            return Boolean.TRUE;
        }
        if ("false".equalsIgnoreCase(text) || "0".equals(text) || "OUT".equalsIgnoreCase(text)) {
            return Boolean.FALSE;
        }
        return fallback;
    }

    private long firstGenericTime(JSONObject data) {
        if (data == null) {
            return -1L;
        }
        for (String field : GENERIC_TIME_FIELDS) {
            long parsed = TimeNormalizer.parse(data.get(field));
            if (parsed > 0) {
                return parsed;
            }
        }
        return -1L;
    }

    private String firstGenericString(JSONObject data, List<String> fields) {
        if (data == null) {
            return null;
        }
        for (String field : fields) {
            String value = data.getString(field);
            if (!isBlank(value)) {
                return value.trim();
            }
        }
        return null;
    }

    private String firstNonBlank(JSONObject data, String... fields) {
        if (data == null) {
            return null;
        }
        for (String field : fields) {
            String value = data.getString(field);
            if (!isBlank(value)) {
                return value.trim();
            }
        }
        return null;
    }

    private String firstTable(SourceFieldMapping mapping) {
        return mapping.getSourceTables().isEmpty() ? null : mapping.getSourceTables().get(0);
    }

    private boolean isBlank(String value) {
        return value == null || value.trim().isEmpty();
    }

    /**
     * 业务时间合理性：过早（<2000）或明显超前于接入时间都视为脏数据。
     * 超前点会成为轨迹末点，使后续正常点全部被判乱序，因此必须前置拦截。
     */
    private String validateBusinessTime(long captureTime, long ingestTime) {
        if (captureTime < MIN_VALID_TIME) {
            return "业务时间早于 2000-01-01: " + captureTime;
        }
        if (captureTime > ingestTime + maxFutureSkewMs) {
            return "业务时间超前接入时间 " + (captureTime - ingestTime) + "ms，超过容忍 "
                    + maxFutureSkewMs + "ms";
        }
        return null;
    }

    private String truncate(String raw) {
        if (raw == null) {
            return null;
        }
        return raw.length() <= MAX_RAW_IN_EVENT ? raw : raw.substring(0, MAX_RAW_IN_EVENT) + "...";
    }
}

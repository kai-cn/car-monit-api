/*
 * @description 信封解析器。负责把 IoTDA 转发的两种消息形态统一成 StandardTrafficEvent：
 *              A) 标准信封 {schemaVersion,eventId,stateType,payload,...}；
 *              B) 历史遗留信封 {operationType,data}（现网 SnapshotFlowKafkaConsumerV2 消费的格式）。
 *              遗留信封没有 stateType 字段，按 data 中的特征列推断来源——这比按 topic 推断可靠，
 *              因为同一 topic 可能混入多张表的数据。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.function;

import org.apache.flink.api.common.functions.OpenContext;
import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.model.StandardEvent;
import com.ruoyi.flink.common.plate.PlateNormalizer;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Json;
import com.ruoyi.flink.job.sink.DlqRecord;
import com.ruoyi.flink.job.source.RawRecord;
import org.apache.flink.streaming.api.functions.ProcessFunction;
import org.apache.flink.util.Collector;
import org.apache.flink.util.OutputTag;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Instant;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 信封解析与标准化。
 */
public class EnvelopeParser extends ProcessFunction<RawRecord, StandardEvent> {

    private static final long serialVersionUID = 1L;
    private static final Logger LOG = LoggerFactory.getLogger(EnvelopeParser.class);

    /** 解析/校验失败侧输出标签。 */
    public static final OutputTag<DlqRecord> INVALID_TAG =
            new OutputTag<DlqRecord>("invalid-records", org.apache.flink.api.common.typeinfo.TypeInformation.of(DlqRecord.class));

    private final PipelineOptions options;
    private transient PlateNormalizer plateNormalizer;
    private transient long parsed;
    private transient long invalid;

    public EnvelopeParser(PipelineOptions options) {
        this.options = options;
    }

    @Override
    public void open(OpenContext parameters) {
        plateNormalizer = new PlateNormalizer(options.plateKeyWithColor());
    }

    @Override
    public void processElement(RawRecord record, Context ctx, Collector<StandardEvent> out) {
        StandardEvent event;
        try {
            event = parse(record);
        } catch (ParseFailure failure) {
            emitInvalid(ctx, record, failure.stateType, failure.code, failure.getMessage());
            return;
        }
        if (!event.isValid()) {
            emitInvalid(ctx, record, event.getStateType(), event.getErrorCode(), event.getErrorMessage());
            return;
        }
        parsed++;
        if (parsed % 100000 == 0) {
            LOG.info("解析进度: parsed={}, invalid={}", parsed, invalid);
        }
        out.collect(event);
    }

    /**
     * 解析单条消息（无副作用，供单测与工具复用）。
     *
     * @return 解析结果；{@code valid=false} 时 errorCode 给出可枚举原因
     * @throws ParseFailure 消息体缺失/非 JSON/缺 payload 等无法继续解析的情况
     */
    public StandardEvent parse(RawRecord record) throws ParseFailure {
        if (plateNormalizer == null) {
            plateNormalizer = new PlateNormalizer(options.plateKeyWithColor());
        }
        if (record.getValue() == null || record.getValue().trim().isEmpty()) {
            throw new ParseFailure(null, "EMPTY_MESSAGE", "消息体为空");
        }
        JsonNode root;
        try {
            root = Json.readTree(record.getValue());
        } catch (Exception e) {
            throw new ParseFailure(null, "PARSE_ERROR", "JSON 解析失败: " + e.getMessage());
        }

        boolean legacy = root.has("data") && root.has("operationType");
        JsonNode payloadNode = legacy ? root.get("data") : root.get("payload");
        if (payloadNode == null || !payloadNode.isObject()) {
            throw new ParseFailure(null, "MISSING_PAYLOAD", "缺少 payload/data 对象");
        }

        StateType stateType = legacy ? inferLegacyType(payloadNode) : StateType.fromCode(text(root, "stateType"));
        if (stateType == null) {
            throw new ParseFailure(null, "UNKNOWN_STATE_TYPE",
                    "无法识别来源: " + (legacy ? "legacy" : text(root, "stateType")));
        }

        String operation = text(root, "operationType");
        if ("DELETE".equalsIgnoreCase(operation)) {
            // 轨迹是追加型事实，不支持物理删除；撤销必须走人工修正/重算流程
            throw new ParseFailure(stateType, "UNSUPPORTED_DELETE", "轨迹链路不接受 DELETE 操作");
        }

        Map<String, Object> payload = toMap(payloadNode);
        StandardEvent event = new StandardEvent();
        event.setStateType(stateType);
        event.setSourceTable(stateType.table());
        event.setPayload(payload);
        event.setKafkaTopic(record.getTopic());
        event.setKafkaPartition(record.getPartition());
        event.setKafkaOffset(record.getOffset());

        String plateRaw = firstNonEmpty(payload, plateFields(stateType));
        if (plateRaw == null && !legacy) {
            plateRaw = text(root, "plateRaw");
        }
        PlateNormalizer.Plate plate = plateNormalizer.parse(plateRaw);
        event.setPlateRaw(plateRaw);
        event.setPlateCore(plate.core());
        event.setPlateColorCode(plate.colorCode());
        event.setPlateKey(plate.key());

        Instant captureTime = resolveTime(stateType, payload, root);
        event.setCaptureTime(captureTime);
        event.setIngestTime(parseInstant(text(root, "ingestTime"), Instant.now()));

        String sourceKey = firstNonEmpty(payload, sourceKeyFields(stateType));
        if (sourceKey == null) {
            sourceKey = text(root, "sourceKey");
        }
        String pointUuid = firstNonEmpty(payload, pointUuidFields(stateType));
        if (pointUuid == null) {
            pointUuid = text(root, "pointUuid");
        }
        if (pointUuid == null) {
            pointUuid = sourceKey;
        }
        event.setSourceKey(sourceKey);
        event.setPointUuid(pointUuid);
        event.setEventId("IOTDA:" + stateType.code() + ":" + (sourceKey == null ? pointUuid : sourceKey));

        event.setLocationCode(resolveLocationCode(stateType, payload, root));
        event.setDirection(resolveDirection(stateType, payload, root));
        event.setSpeed(intOrNull(payload, "vehiclespeed", "speed"));
        event.setLon(doubleOrNull(payload, "lon", "longitude"));
        event.setLat(doubleOrNull(payload, "lat", "latitude"));

        // 校验：缺车牌/时间/唯一键的流水无法参与轨迹拼接，必须进 DLQ 而不是静默丢弃
        if (!plate.valid()) {
            event.invalidate("INVALID_PLATE", "车牌非法: " + plateRaw);
        } else if (captureTime == null) {
            event.invalidate("INVALID_TIME", "业务时间缺失或格式非法");
        } else if (pointUuid == null || pointUuid.isEmpty()) {
            event.invalidate("MISSING_POINT_UUID", "缺少唯一标识");
        }
        if (operation != null && !"INSERT".equalsIgnoreCase(operation)) {
            // UPDATE 与 INSERT 使用同一 pointUuid，下游按 pointUuid 去重即等价于「保留首版」，
            // 这里显式标记，便于后续做修正流时区分
            event.getQualityFlags().add("LEGACY_" + operation.toUpperCase());
        }
        return event;
    }

    private void emitInvalid(Context ctx, RawRecord record, StateType type, String code, String message) {
        invalid++;
        DlqRecord dlq = new DlqRecord();
        dlq.setRawMessage(record.getValue());
        dlq.setKafkaTopic(record.getTopic());
        dlq.setKafkaPartition(record.getPartition());
        dlq.setKafkaOffset(record.getOffset());
        dlq.setStateType(type == null ? null : type.code());
        dlq.setErrorCode(code);
        dlq.setErrorMessage(message);
        dlq.setFailedAt(System.currentTimeMillis());
        dlq.setJobVersion("trail-job-1.0.0");
        ctx.output(EnvelopeParser.INVALID_TAG, dlq);
    }

    /**
     * 遗留信封来源推断。顺序按「特征列唯一性」排列，避免误判：
     * transtime 只出现在卡口流水，checkTime 只出现在称重，headcapturetime 只出现在省界抓拍。
     */
    private StateType inferLegacyType(JsonNode data) {
        if (data.hasNonNull("transtime")) {
            return StateType.FEE_RECORD;
        }
        if (data.hasNonNull("extime") && (data.hasNonNull("extollstationid") || data.hasNonNull("exvehicleid"))) {
            return StateType.FEE_STATION_EXIT;
        }
        if (data.hasNonNull("entime") && data.hasNonNull("entollstationid") && !data.hasNonNull("extime")) {
            return StateType.FEE_STATION_ENTER;
        }
        if (data.hasNonNull("checktime") || data.hasNonNull("checkTime")) {
            return StateType.BORDER_WEIGHING;
        }
        if (data.hasNonNull("headcapturetime")) {
            return StateType.PROV_CAPTURE;
        }
        if (data.hasNonNull("crosstime")) {
            return StateType.SERVICE_AREA_CAPTURE;
        }
        if (data.hasNonNull("snapshottime")) {
            return data.hasNonNull("gantrycode") ? StateType.GANTRY_CAPTURE : StateType.STATION_CAPTURE;
        }
        String datasource = text(data, "datasource");
        if (datasource == null) {
            datasource = text(data, "dataSource");
        }
        return StateType.fromCode(datasource);
    }

    private Instant resolveTime(StateType type, Map<String, Object> payload, JsonNode root) {
        switch (type) {
            case GANTRY_CAPTURE:
            case STATION_CAPTURE:
                return parseInstant(firstNonEmpty(payload, new String[]{"snapshottime", "snapshottimeunix"}), null);
            case PROV_CAPTURE:
                return parseInstant(firstNonEmpty(payload, new String[]{"headcapturetime", "headcapturetimeunix",
                        "sidecapturetime", "tailcapturetime"}), null);
            case BORDER_WEIGHING:
                return parseInstant(firstNonEmpty(payload, new String[]{"checktime", "checktimeunix"}), null);
            case FEE_RECORD:
                return parseInstant(firstNonEmpty(payload, new String[]{"transtime"}), null);
            case FEE_STATION_ENTER:
                return parseInstant(firstNonEmpty(payload, new String[]{"entime"}), null);
            case FEE_STATION_EXIT:
                return parseInstant(firstNonEmpty(payload, new String[]{"extime"}), null);
            case SERVICE_AREA_CAPTURE:
                return parseInstant(firstNonEmpty(payload, new String[]{"crosstime"}), null);
            default:
                return parseInstant(text(root, "eventTime"), null);
        }
    }

    private String[] plateFields(StateType type) {
        switch (type) {
            case BORDER_WEIGHING:
                return new String[]{"plateno"};
            case FEE_RECORD:
                return new String[]{"vehicleplate", "obuvehicleplate", "cpuvehicleplate"};
            case FEE_STATION_ENTER:
                return new String[]{"identifyvehicleid", "vehicleid", "envehicleid"};
            case FEE_STATION_EXIT:
                return new String[]{"exvehicleid", "envehicleid", "identifyvehicleid"};
            case SERVICE_AREA_CAPTURE:
                return new String[]{"plateno"};
            case PROV_CAPTURE:
                return new String[]{"platenumber", "tailplatenumber"};
            default:
                return new String[]{"platenumber"};
        }
    }

    private String[] sourceKeyFields(StateType type) {
        switch (type) {
            case FEE_STATION_ENTER:
            case FEE_STATION_EXIT:
                return new String[]{"id", "passid"};
            case BORDER_WEIGHING:
            case SERVICE_AREA_CAPTURE:
                return new String[]{"datauuid", "big_id"};
            case PROV_CAPTURE:
                return new String[]{"big_id", "guid", "datauuid"};
            default:
                return new String[]{"big_id", "datauuid"};
        }
    }

    private String[] pointUuidFields(StateType type) {
        switch (type) {
            case GANTRY_CAPTURE:
            case STATION_CAPTURE:
                return new String[]{"datauuid", "big_id"};
            case PROV_CAPTURE:
                return new String[]{"guid", "datauuid", "big_id"};
            case FEE_RECORD:
                return new String[]{"big_id", "tradeid", "passid"};
            case FEE_STATION_ENTER:
            case FEE_STATION_EXIT:
                return new String[]{"id", "passid"};
            default:
                return new String[]{"datauuid", "big_id"};
        }
    }

    private String resolveLocationCode(StateType type, Map<String, Object> payload, JsonNode root) {
        switch (type) {
            case GANTRY_CAPTURE:
            case PROV_CAPTURE:
            case BORDER_WEIGHING: {
                String ip = firstNonEmpty(payload, new String[]{"deviceip", "devicecode", "ipaddress"});
                if (ip != null) {
                    return "gantryip:" + ip;
                }
                // 门架上报缺 IP（或模拟器从字典加载到无 IP 门架）时按 gantrycode 兜底，
                // 避免 DictionaryBroadcastFunction 落到 gantrycapture:<pointUuid> 伪设备编码。
                String gantryCode = firstNonEmpty(payload, new String[]{"gantrycode", "gantryid"});
                return gantryCode == null ? null : "gantry:" + gantryCode;
            }
            case STATION_CAPTURE: {
                String ip = firstNonEmpty(payload, new String[]{"deviceip"});
                if (ip != null) {
                    return "tollip:" + ip;
                }
                String tollCode = firstNonEmpty(payload, new String[]{"tollcode"});
                return tollCode == null ? null : "toll:" + tollCode;
            }
            case FEE_RECORD: {
                String gantryId = firstNonEmpty(payload, new String[]{"gantryid"});
                return gantryId == null ? null : "gantry:" + gantryId;
            }
            case FEE_STATION_ENTER: {
                String toll = firstNonEmpty(payload, new String[]{"entollstationid"});
                return toll == null ? null : "toll:" + toll;
            }
            case FEE_STATION_EXIT: {
                String toll = firstNonEmpty(payload, new String[]{"extollstationid", "entollstationid"});
                return toll == null ? null : "toll:" + toll;
            }
            case SERVICE_AREA_CAPTURE: {
                String ip = firstNonEmpty(payload, new String[]{"ipaddress"});
                if (ip != null) {
                    return "serviceip:" + ip;
                }
                String name = firstNonEmpty(payload, new String[]{"servicename"});
                return name == null ? null : "service:" + name;
            }
            default:
                return text(root, "locationCode");
        }
    }

    private Boolean resolveDirection(StateType type, Map<String, Object> payload, JsonNode root) {
        if (type == StateType.FEE_STATION_ENTER) {
            return Boolean.TRUE;
        }
        if (type == StateType.FEE_STATION_EXIT) {
            return Boolean.FALSE;
        }
        if (type == StateType.STATION_CAPTURE) {
            String code = firstNonEmpty(payload, new String[]{"maindirection", "cardirectioncode"});
            if (code != null) {
                return "1".equals(code) || "入口".equals(code);
            }
        }
        if (root.hasNonNull("direction")) {
            return root.get("direction").asBoolean();
        }
        return null;
    }

    private Map<String, Object> toMap(JsonNode node) {
        Map<String, Object> map = new LinkedHashMap<String, Object>();
        Iterator<Map.Entry<String, JsonNode>> fields = node.fields();
        while (fields.hasNext()) {
            Map.Entry<String, JsonNode> entry = fields.next();
            JsonNode value = entry.getValue();
            if (value == null || value.isNull()) {
                map.put(entry.getKey(), null);
            } else if (value.isNumber()) {
                map.put(entry.getKey(), value.numberValue());
            } else if (value.isBoolean()) {
                map.put(entry.getKey(), value.booleanValue());
            } else if (value.isObject() || value.isArray()) {
                map.put(entry.getKey(), value.toString());
            } else {
                map.put(entry.getKey(), value.asText());
            }
        }
        return map;
    }

    private String firstNonEmpty(Map<String, Object> payload, String[] keys) {
        for (String key : keys) {
            Object value = payload.get(key);
            if (value == null) {
                for (Map.Entry<String, Object> entry : payload.entrySet()) {
                    if (entry.getKey().equalsIgnoreCase(key) && entry.getValue() != null) {
                        value = entry.getValue();
                        break;
                    }
                }
            }
            if (value != null) {
                String text = String.valueOf(value).trim();
                if (!text.isEmpty() && !"null".equalsIgnoreCase(text)) {
                    return text;
                }
            }
        }
        return null;
    }

    private String text(JsonNode node, String field) {
        if (node == null || !node.hasNonNull(field)) {
            return null;
        }
        String value = node.get(field).asText();
        return value == null || value.trim().isEmpty() ? null : value.trim();
    }

    private Instant parseInstant(String value, Instant fallback) {
        if (value == null) {
            return fallback;
        }
        Instant parsed = TimeSupport.parse(value);
        return parsed == null ? fallback : parsed;
    }

    private Integer intOrNull(Map<String, Object> payload, String... keys) {
        String value = firstNonEmpty(payload, keys);
        if (value == null) {
            return null;
        }
        try {
            return (int) Double.parseDouble(value);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private Double doubleOrNull(Map<String, Object> payload, String... keys) {
        String value = firstNonEmpty(payload, keys);
        if (value == null) {
            return null;
        }
        try {
            return Double.parseDouble(value);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    /** 供测试与工具复用。 */
    public static OutputTag<DlqRecord> invalidTag() {
        return INVALID_TAG;
    }

    /** 解析阶段不可恢复错误。 */
    public static class ParseFailure extends Exception {
        private static final long serialVersionUID = 1L;
        private final transient StateType stateType;
        private final String code;

        public ParseFailure(StateType stateType, String code, String message) {
            super(message);
            this.stateType = stateType;
            this.code = code;
        }

        public StateType getStateType() {
            return stateType;
        }

        public String getCode() {
            return code;
        }
    }
}

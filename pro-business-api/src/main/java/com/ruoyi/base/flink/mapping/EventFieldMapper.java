package com.ruoyi.base.flink.mapping;

import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.model.TrafficEvent;
import com.ruoyi.base.flink.normalize.PlateNormalizer;
import com.ruoyi.base.flink.normalize.TimeNormalizer;

import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;
import java.util.UUID;

/**
 * 兼容三种上游契约：
 * 1. 标准事件（schemaVersion/stateType/pointUuid/captureTime/locationCode）；
 * 2. legacy 信封（operationType + data）；
 * 3. Debezium CDC（payload.after）。
 */
public final class EventFieldMapper {

    private static final Set<String> ENTER_KEYS = new HashSet<>(Arrays.asList("entime", "entollstationid"));
    private static final Set<String> EXIT_KEYS = new HashSet<>(Arrays.asList("extime", "exvehicleid", "extollstationid"));
    private static final Set<String> FEE_KEYS = new HashSet<>(Arrays.asList("transtime", "gantryid", "fee"));
    private static final Set<String> GANTRY_KEYS = new HashSet<>(Arrays.asList("snapshottime", "deviceip"));

    private EventFieldMapper() {
    }

    public static TrafficEvent map(JSONObject root) {
        JSONObject data = unwrap(root);
        String stateType = normalizeStateType(first(root.getString("stateType"),
                root.getString("eventType"), data.getString("stateType"), data.getString("eventType")));
        if (stateType == null) {
            stateType = inferStateType(data);
        }
        if (stateType == null) {
            throw new IllegalArgumentException("无法推断事件类型");
        }
        String plate = first(root.getString("plateRaw"), root.getString("plateNumber"),
                data.getString("plateRaw"), data.getString("plateNumber"), data.getString("platenumber"),
                data.getString("vehicleid"), data.getString("vehicleplate"),
                data.getString("exvehicleid"), data.getString("envehicleid"));
        if (plate == null || plate.trim().isEmpty()) {
            throw new IllegalArgumentException("缺少车牌");
        }
        Object timeValue = firstNonNull(root.get("captureTime"), root.get("eventTime"), root.get("timestamp"));
        if (timeValue == null) {
            timeValue = eventTimeField(data, stateType);
        }
        long captureTime = TimeNormalizer.toEpochMillis(timeValue);
        String location = first(root.getString("locationCode"), data.getString("locationCode"),
                data.getString("deviceid"), data.getString("deviceId"));
        if (location == null) {
            location = locationFrom(data, stateType);
        }
        String pointUuid = first(root.getString("pointUuid"), root.getString("eventId"),
                data.getString("pointUuid"), data.getString("bigId"), data.getString("big_id"),
                data.getString("id"));
        if (pointUuid == null) {
            pointUuid = UUID.randomUUID().toString().replace("-", "");
        }
        String sourceSystem = first(root.getString("sourceSystem"), root.getString("operationType"), "IOTDA");
        String payloadJson = data.toJSONString();

        TrafficEvent event = new TrafficEvent();
        event.setPointUuid(pointUuid);
        event.setPlateRaw(plate);
        event.setPlateKey(PlateNormalizer.normalize(plate));
        event.setStateType(stateType);
        event.setCaptureTime(captureTime);
        event.setLocationCode(location == null ? "" : location);
        event.setSourceSystem(sourceSystem);
        event.setSourceKey(first(root.getString("sourceKey"), pointUuid));
        event.setPayloadJson(payloadJson);
        event.setRawJson(root.toJSONString());
        return event;
    }

    private static JSONObject unwrap(JSONObject root) {
        JSONObject payload = root.getJSONObject("payload");
        if (payload != null && payload.getJSONObject("after") != null) {
            return payload.getJSONObject("after");
        }
        if (root.getJSONObject("after") != null) {
            return root.getJSONObject("after");
        }
        JSONObject data = root.getJSONObject("data");
        return data == null ? root : data;
    }

    private static String inferStateType(JSONObject data) {
        if (containsAny(data, EXIT_KEYS)) {
            return "FeeStationExit";
        }
        if (containsAny(data, ENTER_KEYS)) {
            return "FeeStationEnter";
        }
        if (containsAny(data, FEE_KEYS)) {
            return "FeeRecord";
        }
        if (containsAny(data, GANTRY_KEYS)) {
            return "GantryCapture";
        }
        return null;
    }

    private static boolean containsAny(JSONObject data, Set<String> keys) {
        for (String key : keys) {
            if (data.containsKey(key) && data.get(key) != null) {
                return true;
            }
        }
        return false;
    }

    private static Object eventTimeField(JSONObject data, String stateType) {
        switch (stateType) {
            case "FeeStationEnter":
                return firstNonNull(data.get("entime"), data.get("snapshottime"), data.get("transtime"));
            case "FeeStationExit":
                return firstNonNull(data.get("extime"), data.get("snapshottime"), data.get("transtime"));
            case "FeeRecord":
                return firstNonNull(data.get("transtime"), data.get("snapshottime"), data.get("extime"));
            default:
                return firstNonNull(data.get("snapshottime"), data.get("transtime"), data.get("entime"));
        }
    }

    private static String locationFrom(JSONObject data, String stateType) {
        switch (stateType) {
            case "FeeStationEnter":
                return withPrefix("station", first(data.getString("entollstationid"), data.getString("stationid")));
            case "FeeStationExit":
                return withPrefix("station", first(data.getString("extollstationid"), data.getString("stationid")));
            case "FeeRecord":
                return withPrefix("gantry", first(data.getString("gantryid"), data.getString("gantrycode")));
            default:
                return withPrefix("gantryip", first(data.getString("deviceip"), data.getString("deviceId")));
        }
    }

    private static String withPrefix(String prefix, String code) {
        if (code == null || code.isEmpty()) {
            return null;
        }
        return code.contains(":") ? code : prefix + ":" + code;
    }

    private static String normalizeStateType(String raw) {
        if (raw == null || raw.trim().isEmpty()) {
            return null;
        }
        String value = raw.trim();
        String lower = value.toLowerCase();
        if (lower.contains("enter") || lower.equals("entry") || lower.equals("in")) {
            return "FeeStationEnter";
        }
        if (lower.contains("exit") || lower.equals("out")) {
            return "FeeStationExit";
        }
        if (lower.contains("fee") || lower.contains("toll") || lower.contains("record")) {
            return "FeeRecord";
        }
        if (lower.contains("gantry") || lower.contains("capture") || lower.contains("snapshot")) {
            return "GantryCapture";
        }
        return value;
    }

    private static Object firstNonNull(Object... values) {
        for (Object value : values) {
            if (value != null) {
                return value;
            }
        }
        return null;
    }

    private static String first(String... values) {
        for (String value : values) {
            if (value != null && !value.trim().isEmpty()) {
                return value;
            }
        }
        return null;
    }
}

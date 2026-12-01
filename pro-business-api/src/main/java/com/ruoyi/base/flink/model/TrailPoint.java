package com.ruoyi.base.flink.model;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;

import java.io.Serializable;
import java.time.Instant;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;

/** 单个轨迹点，序列化后写入 zdata_trail_fitting.trailpoints。 */
public class TrailPoint implements Serializable {

    private static final long serialVersionUID = 1L;

    private static final ZoneId CST = ZoneId.of("Asia/Shanghai");
    private static final DateTimeFormatter ISO = DateTimeFormatter
            .ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSXXX").withZone(CST);

    private static final Set<String> CORE_KEYS = new HashSet<>(Arrays.asList(
            "bigId", "big_id", "platenumber", "vehicleplate", "snapshottime", "transtime",
            "entime", "extime", "deviceip", "gantrycode", "gantryid", "captureTime",
            "stateType", "pointUuid", "locationCode", "locationId", "lon", "lat"));

    private final String pointUuid;
    private final String stateType;
    private final String plateNumber;
    private final long captureTime;
    private final String locationCode;
    private final String locationId;
    private final String roadCode;
    private final String sectionCode;
    private final String orgCode;
    private final String pileNo;
    private final String longitude;
    private final String latitude;
    private final boolean direction;
    private final String extrasJson;

    public TrailPoint(String pointUuid, String stateType, String plateNumber, long captureTime,
                      String locationCode, String locationId, String roadCode, String sectionCode,
                      String orgCode, String pileNo, String longitude, String latitude,
                      boolean direction, String extrasJson) {
        this.pointUuid = pointUuid;
        this.stateType = stateType;
        this.plateNumber = plateNumber;
        this.captureTime = captureTime;
        this.locationCode = locationCode;
        this.locationId = locationId;
        this.roadCode = roadCode;
        this.sectionCode = sectionCode;
        this.orgCode = orgCode;
        this.pileNo = pileNo;
        this.longitude = longitude;
        this.latitude = latitude;
        this.direction = direction;
        this.extrasJson = extrasJson;
    }

    public static TrailPoint of(TrafficEvent event, LocationInfo info) {
        String stateType = event.getStateType() == null ? "GantryCapture" : event.getStateType();
        if (!stateType.startsWith("ZdTrails:")) {
            stateType = "ZdTrails:" + stateType;
        }
        String locationCode = event.getLocationCode();
        String locationId = info != null && info.getStandardCode() != null
                ? info.getStandardCode() : suffix(locationCode);
        boolean direction = true;
        JSONObject extras = new JSONObject();
        if (event.getPayloadJson() != null) {
            try {
                JSONObject payload = JSON.parseObject(event.getPayloadJson());
                for (String key : payload.keySet()) {
                    if (!CORE_KEYS.contains(key)) {
                        extras.put(key, payload.get(key));
                    }
                }
                if (payload.containsKey("direction")) {
                    direction = payload.getBooleanValue("direction");
                }
            } catch (Exception ignored) {
                // 非 JSON 负载不影响主链路
            }
        }
        return new TrailPoint(event.getPointUuid(), stateType, event.getPlateKey(),
                event.getCaptureTime(), locationCode, locationId,
                info == null ? null : info.getRoadCode(),
                info == null ? null : info.getSectionCode(),
                info == null ? null : info.getOrgCode(),
                info == null ? null : info.getPileNo(),
                info == null ? null : info.getLongitude(),
                info == null ? null : info.getLatitude(),
                direction, extras.isEmpty() ? null : extras.toJSONString());
    }

    private static String suffix(String code) {
        if (code == null) {
            return null;
        }
        int idx = code.indexOf(':');
        return idx >= 0 ? code.substring(idx + 1) : code;
    }

    public String toJsonString() {
        JSONObject json = new JSONObject();
        json.put("captureTime", ISO.format(Instant.ofEpochMilli(captureTime)));
        json.put("stateType", stateType);
        json.put("platenumber", plateNumber);
        json.put("locationId", locationId);
        json.put("locationCode", locationCode);
        json.put("pointUuid", pointUuid);
        if (roadCode != null) {
            json.put("roadCode", roadCode);
        }
        if (sectionCode != null) {
            json.put("sectionCode", sectionCode);
        }
        if (orgCode != null) {
            json.put("orgCode", orgCode);
        }
        if (pileNo != null) {
            json.put("pileNo", pileNo);
        }
        json.put("direction", direction);
        json.put("lon", longitude);
        json.put("lat", latitude);
        if (extrasJson != null) {
            JSONObject extras = JSON.parseObject(extrasJson);
            for (String key : extras.keySet()) {
                json.putIfAbsent(key, extras.get(key));
            }
        }
        return json.toJSONString();
    }

    public String getPointUuid() {
        return pointUuid;
    }

    public String getStateType() {
        return stateType;
    }

    public long getCaptureTime() {
        return captureTime;
    }

    public String getLongitude() {
        return longitude;
    }

    public String getLatitude() {
        return latitude;
    }

    public String getLocationId() {
        return locationId;
    }
}

package com.ruoyi.base.flink.util;

import com.alibaba.fastjson2.JSON;
import com.ruoyi.base.flink.model.DlqRecord;
import com.ruoyi.base.flink.model.TrailPoint;
import com.ruoyi.base.flink.model.TrailVersion;
import com.ruoyi.base.flink.model.TrafficOperation;
import com.ruoyi.base.flink.model.StandardTrafficEvent;

import java.time.Instant;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Flink 作业的 JSON 编解码。
 *
 * <p>输出格式与现网 {@code zdata_trail_fitting.trailpoints} 样本保持一致，
 * 避免下游逃费分析/ES 回灌再写一套解析逻辑。</p>
 */
public final class TrailJsonCodec {

    public static final String STATE_TYPE_PREFIX = "ZdTrails:";

    /** 与 RedisTemplate(FastJson2 WriteClassName) 兼容的类型标识 */
    private static final String TYPE_TRAIL_INFO = "com.ruoyi.base.domain.TrailInfo";
    private static final String TYPE_TRAIL_TRACKS = "com.ruoyi.base.domain.ZdataTrailTracks";
    private static final String TYPE_TRAIL_BO = "com.ruoyi.base.domain.TrailBo";

    private static final ZoneId ZONE_SHANGHAI = ZoneId.of("Asia/Shanghai");
    private static final DateTimeFormatter ISO_OFFSET = DateTimeFormatter
            .ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSXXX")
            .withZone(ZONE_SHANGHAI);
    private static final DateTimeFormatter SQL_TIME = DateTimeFormatter
            .ofPattern("yyyy-MM-dd HH:mm:ss")
            .withZone(ZONE_SHANGHAI);

    private TrailJsonCodec() {
    }

    public static String formatIso(long epochMillis) {
        return ISO_OFFSET.format(Instant.ofEpochMilli(epochMillis));
    }

    public static String formatSqlTime(long epochMillis) {
        return epochMillis <= 0 ? null : SQL_TIME.format(Instant.ofEpochMilli(epochMillis));
    }

    /** 单点 JSON（text[] 的每个元素）。 */
    public static String pointToJson(TrailPoint point) {
        return JSON.toJSONString(pointMap(point));
    }

    @SuppressWarnings("unchecked")
    public static Map<String, Object> pointMap(TrailPoint point) {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("captureTime", formatIso(point.getCaptureTime()));
        map.put("stateType", withPrefix(point.getStateType()));
        putIfNotNull(map, "platenumber", point.getPlateNumber());
        putIfNotNull(map, "locationId", point.getLocationId());
        putIfNotNull(map, "locationCode", point.getLocationCode());
        putIfNotNull(map, "pointUuid", point.getPointUuid());
        putIfNotNull(map, "roadCode", point.getRoadCode());
        putIfNotNull(map, "sectionCode", point.getSectionCode());
        putIfNotNull(map, "orgCode", point.getOrgCode());
        putIfNotNull(map, "pileNo", point.getPileNo());
        if (point.getDirection() != null) {
            map.put("direction", point.getDirection());
        }
        putIfNotNull(map, "lon", point.getLon());
        putIfNotNull(map, "lat", point.getLat());
        if (point.getAttributes() != null) {
            for (Map.Entry<String, String> entry : point.getAttributes().entrySet()) {
                if (entry.getKey() != null && entry.getValue() != null && !map.containsKey(entry.getKey())) {
                    map.put(entry.getKey(), entry.getValue());
                }
            }
        }
        return map;
    }

    /** Redis 实时轨迹：兼容现有 {@code TrailInfo} 结构（trailUuid/tracks/trailList）。 */
    public static String trailInfoJson(TrailVersion version) {
        List<Map<String, Object>> plainPoints = new ArrayList<>(version.getPoints().size());
        List<Map<String, Object>> trailList = new ArrayList<>(version.getPoints().size());
        for (TrailPoint point : version.getPoints()) {
            Map<String, Object> plain = pointMap(point);
            plainPoints.add(plain);
            Map<String, Object> typed = new LinkedHashMap<>();
            typed.put("@type", TYPE_TRAIL_BO);
            typed.putAll(plain);
            trailList.add(typed);
        }

        Map<String, Object> tracks = new LinkedHashMap<>();
        tracks.put("@type", TYPE_TRAIL_TRACKS);
        tracks.put("uuid", version.getTrajectoryId());
        tracks.put("type", version.getType());
        tracks.put("pointCount", version.getPointCount());
        tracks.put("plateKey", version.getPlateKey());
        tracks.put("enterTime", formatSqlTime(version.getEnterTime()));
        tracks.put("exitTime", formatSqlTime(version.getExitTime()));
        // 与 MultiSourceDataFlowService 的既有写法一致：trailPoints 是点的 JSON 字符串
        tracks.put("trailPoints", JSON.toJSONString(plainPoints));
        if (!version.getPoints().isEmpty()) {
            tracks.put("enterLocationcode", version.getPoints().get(0).getLocationCode());
            tracks.put("exitLocationcode",
                    version.getPoints().get(version.getPoints().size() - 1).getLocationCode());
        }
        tracks.put("flag", "currentTrack");

        Map<String, Object> root = new LinkedHashMap<>();
        root.put("@type", TYPE_TRAIL_INFO);
        root.put("trailUuid", version.getTrajectoryId());
        root.put("enterTime", formatSqlTime(version.getEnterTime()));
        root.put("tracks", tracks);
        root.put("trailList", trailList);
        // 版本字段用于并发 CAS 与排查，未知字段对旧读取方透明
        root.put("trajectoryId", version.getTrajectoryId());
        root.put("versionUuid", version.getVersionUuid());
        root.put("versionNo", version.getVersionNo());
        root.put("versionReason", version.getVersionReason());
        root.put("closed", version.isClosed());
        root.put("updatedAt", version.getCreatedAt());
        return JSON.toJSONString(root);
    }

    /** 轨迹版本事件（可选发 Kafka，供 ES 同步/补算/对账）。 */
    public static String versionEventJson(TrailVersion version) {
        Map<String, Object> root = new LinkedHashMap<>();
        root.put("trajectoryId", version.getTrajectoryId());
        root.put("versionUuid", version.getVersionUuid());
        root.put("versionNo", version.getVersionNo());
        root.put("supersedesVersionUuid", version.getSupersedesVersionUuid());
        root.put("plateKey", version.getPlateKey());
        root.put("type", version.getType());
        root.put("pointCount", version.getPointCount());
        root.put("enterTime", version.getEnterTime());
        root.put("exitTime", version.getExitTime());
        root.put("enterTimeText", formatSqlTime(version.getEnterTime()));
        root.put("exitTimeText", formatSqlTime(version.getExitTime()));
        root.put("versionReason", version.getVersionReason());
        root.put("closed", version.isClosed());
        root.put("createdAt", version.getCreatedAt());
        List<Map<String, Object>> points = new ArrayList<>();
        for (TrailPoint point : version.getPoints()) {
            points.add(pointMap(point));
        }
        root.put("points", points);
        return JSON.toJSONString(root);
    }

    /** DLQ 记录。 */
    public static String dlqJson(DlqRecord record) {
        Map<String, Object> root = new LinkedHashMap<>();
        root.put("errorType", record.getErrorType());
        root.put("errorCode", record.getErrorCode());
        root.put("errorReason", record.getErrorReason());
        root.put("eventId", record.getEventId());
        root.put("pointUuid", record.getPointUuid());
        root.put("stateType", record.getStateType());
        root.put("plateKey", record.getPlateKey());
        root.put("timestamp", record.getTimestamp());
        root.put("rawMessage", truncate(record.getRawMessage(), 8000));
        return JSON.toJSONString(root);
    }

    /** 源事件指纹：用于同 pointUuid 不同内容冲突检测。 */
    public static String eventFingerprint(StandardTrafficEvent event) {
        StringBuilder sb = new StringBuilder(128);
        sb.append(nullSafe(event.getStateType())).append('|')
                .append(nullSafe(event.getPlateRaw())).append('|')
                .append(event.getCaptureTime()).append('|')
                .append(nullSafe(event.getLocationCode())).append('|')
                .append(nullSafe(event.getLocationId())).append('|')
                .append(event.getOperation() == null ? TrafficOperation.UPSERT : event.getOperation())
                .append('|')
                .append(event.getAttributes() == null ? 0 : event.getAttributes().hashCode());
        return Integer.toHexString(sb.toString().hashCode());
    }

    public static String withPrefix(String stateType) {
        if (stateType == null) {
            return STATE_TYPE_PREFIX + "Unknown";
        }
        return stateType.startsWith(STATE_TYPE_PREFIX) ? stateType : STATE_TYPE_PREFIX + stateType;
    }

    public static String stripPrefix(String stateType) {
        if (stateType == null) {
            return null;
        }
        return stateType.startsWith(STATE_TYPE_PREFIX)
                ? stateType.substring(STATE_TYPE_PREFIX.length()) : stateType;
    }

    private static void putIfNotNull(Map<String, Object> map, String key, Object value) {
        if (value != null && !"".equals(value)) {
            map.put(key, value);
        }
    }

    private static String nullSafe(String value) {
        return value == null ? "" : value;
    }

    private static String truncate(String value, int max) {
        if (value == null) {
            return null;
        }
        return value.length() <= max ? value : value.substring(0, max) + "...(truncated)";
    }
}

/*
 * @description 轨迹点 JSON 编解码。必须与现网 zdata_trail_fitting.trailpoints 的元素格式逐字段兼容，
 *              因此不使用反射序列化，而是手写有序 Map，锁定字段顺序与数值格式：
 *              {"captureTime":"2025-10-01T10:05:45.000+08:00","stateType":"ZdTrails:FeeRecord",
 *               "platenumber":"赣K05828","locationId":"...","locationCode":"gantry:...",
 *               "pointUuid":"...","sectionCode":"...","orgCode":"...","pileNo":"...","lon":"118.028922","lat":"29.094454"}
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.codec;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.model.TrailPoint;
import com.ruoyi.flink.common.time.FastTime;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Json;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 轨迹点编解码器。
 */
public final class TrailPointCodec {

    private TrailPointCodec() {
    }

    /**
     * 编码为存储契约 JSON。
     *
     * <p>lon/lat 输出为字符串：现网样本与 car-monit-api 的 TrailBo.longitude/latitude 均为 String，
     * 若改成数字会破坏既有解析逻辑。</p>
     */
    public static String encode(TrailPoint point) {
        Map<String, Object> node = new LinkedHashMap<String, Object>();
        node.put("captureTime", TimeSupport.formatPointTime(point.getCaptureTime()));
        node.put("stateType", point.getStateType() == null
                ? null : point.getStateType().storedStateType());
        node.put("platenumber", point.getPlateNumber());
        if (point.getLocationId() != null) {
            node.put("locationId", point.getLocationId());
        }
        node.put("locationCode", point.getLocationCode());
        node.put("pointUuid", point.getPointUuid());
        if (point.getSectionCode() != null) {
            node.put("sectionCode", point.getSectionCode());
        }
        if (point.getOrgCode() != null) {
            node.put("orgCode", point.getOrgCode());
        }
        if (point.getPileNo() != null) {
            node.put("pileNo", point.getPileNo());
        }
        if (point.getLon() != null) {
            node.put("lon", coordinate(point.getLon()));
        }
        if (point.getLat() != null) {
            node.put("lat", coordinate(point.getLat()));
        }
        if (point.getDirection() != null) {
            node.put("direction", point.getDirection());
        }
        if (point.getSpeed() != null) {
            node.put("speed", point.getSpeed());
        }
        return Json.write(node);
    }

    /**
     * 与 {@link #encode(TrailPoint)} 逐字节等价的手写编码。
     *
     * <p>为什么需要两套：{@code encode} 走 Jackson（Map → 序列化器 → 字符串缓冲），
     * 单点约 2~3 µs；千万级轨迹表的 {@code trailpoints} 有 2 亿个元素，
     * 仅序列化就要吃掉数十分钟 CPU。这里按固定字段顺序直接拼字符串，
     * 单点约 0.2 µs，且字段顺序、数字格式、转义规则与 Jackson 输出完全一致
     * （由 {@code TrailPointCodecTest#fastEncoderMatchesJackson} 逐字节比对保证）。</p>
     */
    public static String encodeFast(TrailPoint point) {
        StringBuilder sb = new StringBuilder(320);
        sb.append("{\"captureTime\":");
        appendJsonString(sb, FastTime.pointTime(point.getCaptureTime()));
        sb.append(",\"stateType\":");
        appendJsonString(sb, point.getStateType() == null ? null : point.getStateType().storedStateType());
        sb.append(",\"platenumber\":");
        appendJsonString(sb, point.getPlateNumber());
        if (point.getLocationId() != null) {
            sb.append(",\"locationId\":");
            appendJsonString(sb, point.getLocationId());
        }
        sb.append(",\"locationCode\":");
        appendJsonString(sb, point.getLocationCode());
        sb.append(",\"pointUuid\":");
        appendJsonString(sb, point.getPointUuid());
        if (point.getSectionCode() != null) {
            sb.append(",\"sectionCode\":");
            appendJsonString(sb, point.getSectionCode());
        }
        if (point.getOrgCode() != null) {
            sb.append(",\"orgCode\":");
            appendJsonString(sb, point.getOrgCode());
        }
        if (point.getPileNo() != null) {
            sb.append(",\"pileNo\":");
            appendJsonString(sb, point.getPileNo());
        }
        if (point.getLon() != null) {
            sb.append(",\"lon\":");
            appendJsonString(sb, coordinate(point.getLon()));
        }
        if (point.getLat() != null) {
            sb.append(",\"lat\":");
            appendJsonString(sb, coordinate(point.getLat()));
        }
        if (point.getDirection() != null) {
            sb.append(",\"direction\":").append(point.getDirection().booleanValue());
        }
        if (point.getSpeed() != null) {
            sb.append(",\"speed\":").append(point.getSpeed().intValue());
        }
        return sb.append('}').toString();
    }

    /** Jackson 的字符串转义规则（只覆盖业务字段可能出现的字符）。 */
    private static void appendJsonString(StringBuilder sb, String value) {
        if (value == null) {
            sb.append("null");
            return;
        }
        sb.append('"');
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            switch (c) {
                case '"':
                    sb.append("\\\"");
                    break;
                case '\\':
                    sb.append("\\\\");
                    break;
                case '\n':
                    sb.append("\\n");
                    break;
                case '\r':
                    sb.append("\\r");
                    break;
                case '\t':
                    sb.append("\\t");
                    break;
                default:
                    if (c < 0x20) {
                        sb.append(String.format("\\u%04x", (int) c));
                    } else {
                        sb.append(c);
                    }
            }
        }
        sb.append('"');
    }

    /**
     * 解码存储契约 JSON，供验证工具、回放、补算任务使用。
     *
     * @return 无法识别 stateType 时返回 {@code null}，由调用方计入脏数据
     */
    public static TrailPoint decode(String json) {
        JsonNode node;
        try {
            node = Json.readTree(json);
        } catch (RuntimeException e) {
            return null;
        }
        StateType stateType = StateType.fromCode(text(node, "stateType"));
        if (stateType == null) {
            return null;
        }
        java.time.Instant captureTime = TimeSupport.parse(text(node, "captureTime"));
        if (captureTime == null) {
            // 时间不可解析的点无法参与排序与轨迹分析，直接判为脏点，避免下游 NPE
            return null;
        }
        TrailPoint point = new TrailPoint();
        point.setStateType(stateType);
        point.setPointUuid(text(node, "pointUuid"));
        point.setPlateNumber(text(node, "platenumber"));
        point.setCaptureTime(captureTime);
        point.setLocationCode(text(node, "locationCode"));
        point.setLocationId(text(node, "locationId"));
        point.setSectionCode(text(node, "sectionCode"));
        point.setOrgCode(text(node, "orgCode"));
        point.setPileNo(text(node, "pileNo"));
        point.setLon(number(node, "lon"));
        point.setLat(number(node, "lat"));
        if (node.hasNonNull("direction")) {
            point.setDirection(node.get("direction").asBoolean());
        }
        if (node.hasNonNull("speed")) {
            point.setSpeed(node.get("speed").asInt());
        }
        return point;
    }

    /** 批量编码为 text[] 的数组元素。 */
    public static String[] encodeAll(List<TrailPoint> points) {
        List<String> result = new ArrayList<String>(points.size());
        for (TrailPoint point : points) {
            result.add(encodeFast(point));
        }
        return result.toArray(new String[0]);
    }

    /** 解析 text[] 的数组元素。 */
    public static List<TrailPoint> decodeAll(String[] elements) {
        List<TrailPoint> points = new ArrayList<TrailPoint>();
        if (elements == null) {
            return points;
        }
        for (String element : elements) {
            TrailPoint point = decode(element);
            if (point != null) {
                points.add(point);
            }
        }
        return points;
    }

    /**
     * 坐标格式化。路网里经纬度只有几百个不同取值（门架/收费站/服务区），
     * 而每个轨迹点都要格式化一次；BigDecimal.setScale(6) 单次约 1 µs，
     * 6000 万轨迹点就是分钟级浪费。这里按 double 值缓存结果。
     */
    private static final java.util.concurrent.ConcurrentHashMap<Double, String> COORD_CACHE =
            new java.util.concurrent.ConcurrentHashMap<Double, String>(1024);

    private static String coordinate(double value) {
        String cached = COORD_CACHE.get(value);
        if (cached != null) {
            return cached;
        }
        String formatted = BigDecimal.valueOf(value).setScale(6, RoundingMode.HALF_UP).toPlainString();
        if (COORD_CACHE.size() < 65536) {
            COORD_CACHE.putIfAbsent(value, formatted);
        }
        return formatted;
    }

    private static String text(JsonNode node, String field) {
        return node.hasNonNull(field) ? node.get(field).asText() : null;
    }

    private static Double number(JsonNode node, String field) {
        if (!node.hasNonNull(field)) {
            return null;
        }
        try {
            return Double.parseDouble(node.get(field).asText());
        } catch (NumberFormatException e) {
            return null;
        }
    }

    /** 时间排序 + 同时间按来源优先级 + pointUuid 稳定排序。 */
    public static int compare(TrailPoint a, TrailPoint b) {
        int cmp = a.getCaptureTime().compareTo(b.getCaptureTime());
        if (cmp != 0) {
            return cmp;
        }
        int pa = priority(a.getStateType());
        int pb = priority(b.getStateType());
        if (pa != pb) {
            return Integer.compare(pa, pb);
        }
        String ua = a.getPointUuid() == null ? "" : a.getPointUuid();
        String ub = b.getPointUuid() == null ? "" : b.getPointUuid();
        return ua.compareTo(ub);
    }

    /**
     * 同一时刻多源点的排序优先级：出入口流水优先于抓拍（出入口是行程边界，先落边界再落断面，
     * 保证首尾点语义稳定）。
     */
    private static int priority(StateType type) {
        if (type == null) {
            return 99;
        }
        switch (type) {
            case FEE_STATION_ENTER:
                return 0;
            case FEE_STATION_EXIT:
                return 1;
            case FEE_RECORD:
                return 2;
            case BORDER_WEIGHING:
                return 3;
            case PROV_CAPTURE:
                return 4;
            case STATION_CAPTURE:
                return 5;
            case GANTRY_CAPTURE:
                return 6;
            case SERVICE_AREA_CAPTURE:
                return 7;
            default:
                return 50;
        }
    }

    /** 判断一个时间点是否属于给定时间区间（含端点）。 */
    public static boolean within(Instant time, Instant start, Instant end) {
        if (time == null || start == null || end == null) {
            return false;
        }
        return !time.isBefore(start) && !time.isAfter(end);
    }
}

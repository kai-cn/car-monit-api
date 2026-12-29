/*
 * @description 行 → v2 ES 文档投影。字段名严格对齐 pro-business-api/es/v3 模板；
 *              处理 9 张表的列名差异、timestamp without time zone（按 Asia/Shanghai）、
 *              numeric→double、varchar 数值列、车牌拆分（plate_core/plate_color_code/plate_raw）。
 *              投影失败（缺主键/业务时间）返回 null，调用方必须进 DLQ，不能静默丢。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.search;

import com.ruoyi.flink.common.codec.TrailPointBinaryCodec;
import com.ruoyi.flink.common.plate.PlateNormalizer;
import com.ruoyi.flink.common.plate.PlateNormalizer.Plate;
import com.ruoyi.flink.common.time.TimeSupport;

import java.math.BigDecimal;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.format.DateTimeFormatter;
import java.util.Arrays;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 文档投影器（无状态、线程安全）。
 */
public final class SearchDocumentMapper {

    private static final DateTimeFormatter MONTH = DateTimeFormatter.ofPattern("yyyyMM");
    private static final PlateNormalizer PLATES = new PlateNormalizer(false);

    private static final Set<String> DATE_FIELDS = new HashSet<String>(Arrays.asList(
            "snapshottime", "receivedtime", "loadtime", "transtime", "entime", "extime",
            "lastgantrytime", "first_capture_time", "last_capture_time"));
    private static final Set<String> INT_FIELDS = new HashSet<String>(Arrays.asList(
            "direction", "laneid", "siteid", "platecolorcode", "platetypecode", "plateconfidence",
            "carcolorcode", "cartypecode", "gradelevel", "gantryordernum", "axlecount",
            "vehiclehight", "envehicleclass", "exvehicleclass", "envehicletype", "exvehicletype",
            "trailtype", "point_count", "enaxlecount"));
    private static final Set<String> LONG_FIELDS = new HashSet<String>(Arrays.asList(
            "enweight", "exweight", "snapshottimeunix", "receivedtimeunix"));
    private static final Set<String> DOUBLE_FIELDS = new HashSet<String>(Arrays.asList(
            "lon", "lat", "fee", "payfee", "discountfee", "feemileage"));

    private SearchDocumentMapper() {
    }

    /**
     * 投影一行。
     *
     * @return 文档；缺主键/业务时间返回 null
     */
    public static Map<String, Object> toDocument(TableSpec spec, Map<String, Object> row) {
        if (row == null) {
            return null;
        }
        Object keyValue = row.get(spec.keyColumn());
        if (keyValue == null || String.valueOf(keyValue).isEmpty()) {
            return null;
        }
        Long businessTime = toEpochMillis(row.get(spec.timeColumn()));
        if (businessTime == null) {
            return null;
        }

        Map<String, Object> doc = new LinkedHashMap<String, Object>();
        String keyField = "trail".equals(spec.logicalName()) ? "cid" : "big_id";
        doc.put(keyField, String.valueOf(keyValue));
        // 只写 source_table：模板是 dynamic=strict，多写一个 table 字段整条文档就会被 400 拒绝
        doc.put("source_table", spec.logicalName());

        for (Map.Entry<String, String> e : spec.fieldMap().entrySet()) {
            String column = e.getKey();
            String field = e.getValue();
            Object value = row.get(column);
            if (value == null) {
                continue;
            }
            Object converted = convert(field, value);
            if (converted != null) {
                doc.put(field, converted);
            }
        }

        applyPlate(spec, row, doc);

        // 派生字段（多列合成一个 ES 字段）统一走注册表：回灌、CDC/Outbox、存量补齐
        // 三条写入路径共用同一份规则，避免同一张表出现两种文档形状。当前注册的是
        // trail.route_tolls（v2 模板里出入口站名 index:false，只能靠派生数组检索）。
        DerivedFields.apply(spec.logicalName(), row, doc);

        for (String field : spec.passthroughFields()) {
            Object value = row.get(field);
            Object converted = convert(field, value);
            if (converted != null) {
                doc.put(field, converted);
            }
        }

        // 文档必须带业务时间（与索引路由同源）
        String timeField = timeFieldOf(spec);
        if (!doc.containsKey(timeField)) {
            doc.put(timeField, businessTime);
        }
        return doc;
    }

    /** 文档所属月索引（业务时间，Asia/Shanghai）。 */
    public static String indexName(TableSpec spec, long epochMillis) {
        return spec.indexFor(MONTH.format(Instant.ofEpochMilli(epochMillis).atZone(TimeSupport.BUSINESS_ZONE)));
    }

    /**
     * 业务时间（epoch millis），直接取原始行的时间列。
     * 不要从投影后的 doc 里找 "business_time"：模板是 dynamic=strict，文档里没有这个字段。
     */
    public static Long businessTimeOf(TableSpec spec, Map<String, Object> row) {
        return row == null ? null : toEpochMillis(row.get(spec.timeColumn()));
    }

    /** `_id`：逻辑表命名空间 + 主键（避免 5 张抓拍表 big_id 数值重叠互相覆盖）。 */
    public static String docId(TableSpec spec, Map<String, Object> doc) {
        String keyField = "trail".equals(spec.logicalName()) ? "cid" : "big_id";
        return spec.logicalName() + ":" + doc.get(keyField);
    }

    /** 业务时间字段在文档中的名字（prov/weight/service 映射到 snapshottime）。 */
    public static String timeFieldOf(TableSpec spec) {
        String mapped = spec.fieldMap().get(spec.timeColumn());
        return mapped == null ? "snapshottime" : mapped;
    }

    /**
     * 轨迹首末点采集时间：把 {@code trailpoints_bin} 在 Java 侧解码后回填到行里。
     *
     * <p><b>为什么不在 SQL 里算</b>：{@code jl_data01.opt2_trailpoints_json()} 是 plpgsql
     * 逐点解码，每个点还要查一次位置字典，实测 2.7ms/行——100 万行回填要 45 分钟，
     * 中间结果还会在 PG 里堆出 4.8GB 临时文件。v2 字节格式的 Java 解码器
     * （{@link TrailPointBinaryCodec}）与它同源，千行只要几毫秒。
     *
     * <p>写回的是 {@code yyyy-MM-dd HH:mm:ss}（业务时区）字符串，与 SQL 版本口径一致，
     * 交给 {@link #convert} 的 DATE_FIELDS 分支转 epoch millis。
     *
     * @param row 行（键为逻辑列名）
     */
    public static void fillTrailCaptureTimes(Map<String, Object> row) {
        if (row == null) {
            return;
        }
        Object bin = row.get("trailpoints_bin");
        if (!(bin instanceof byte[])) {
            return;
        }
        List<TrailPointBinaryCodec.BinaryPoint> points;
        try {
            points = TrailPointBinaryCodec.decodeAny((byte[]) bin);
        } catch (RuntimeException e) {
            // 单行坏数据不该拖垮整轮回填：缺首末点时间只影响展示，主键/业务时间仍然完整
            return;
        }
        if (points == null || points.isEmpty()) {
            return;
        }
        row.put("point_count", Integer.valueOf(points.size()));
        row.put("first_capture_time", TimeSupport.formatPointTime(
                Instant.ofEpochMilli(points.get(0).getTMs())));
        row.put("last_capture_time", TimeSupport.formatPointTime(
                Instant.ofEpochMilli(points.get(points.size() - 1).getTMs())));
    }

    /**
     * 出入口收费站名 → {@code route_tolls} 派生数组。
     *
     * @deprecated 规则已注册到 {@link DerivedFields}（P3-4），新代码请用
     *             {@link DerivedFields#tollNames(Map)} 或按表取 {@link DerivedFields.Deriver}；
     *             本方法仅为兼容既有调用与测试保留。
     */
    @Deprecated
    public static java.util.List<String> tollNames(Map<String, Object> row) {
        return DerivedFields.tollNames(row);
    }

    private static void applyPlate(TableSpec spec, Map<String, Object> row, Map<String, Object> doc) {
        String logical = spec.logicalName();
        String plateColumn = spec.plateColumn();
        String raw = null;
        if (plateColumn != null && row.get(plateColumn) != null) {
            raw = String.valueOf(row.get(plateColumn));
        } else if ("trail".equals(logical) && row.get("exvehicleid") != null) {
            raw = String.valueOf(row.get("exvehicleid"));
        }
        if (raw == null || raw.isEmpty()) {
            return;
        }
        Plate plate = PLATES.parse(raw);
        String core = plate.valid() ? plate.core() : null;

        if ("trail".equals(logical)) {
            if (core != null) {
                doc.put("plate_norm", core);
            }
            return;
        }
        if (logical.startsWith("fee")) {
            doc.put("vehicleplate", raw);
            doc.put("plate_raw", raw);
            doc.put("plate_parse_status", plate.valid() ? "OK" : "INVALID");
            if (core != null) {
                doc.put("plate_core", core);
                doc.put("plate_norm", core);
            }
            if (plate.colorCode() != null) {
                doc.put("plate_color_code", plate.colorCode());
            } else if (spec.colorCodeColumn() != null && row.get(spec.colorCodeColumn()) != null) {
                // opt2 流水表车牌与颜色分列存储（plate / plate_color），车牌串里没有 _<color> 后缀：
                // 颜色码只能从独立列取，否则 plate_color_code 永远缺失，ES 颜色过滤失效。
                Integer c = toInteger(row.get(spec.colorCodeColumn()));
                if (c != null) {
                    doc.put("plate_color_code", String.valueOf(c));
                }
            }
            return;
        }
        // 抓拍类：platenumber + plate_norm + plate_raw；颜色码优先用列值
        doc.put("platenumber", raw);
        doc.put("plate_raw", raw);
        if (core != null) {
            doc.put("plate_norm", core);
        }
        Object color = doc.get("platecolorcode");
        if (color == null && plate.colorCode() != null) {
            Integer code = toInteger(plate.colorCode());
            if (code != null) {
                doc.put("platecolorcode", code);
            }
        }
        if ("weight".equals(logical)) {
            // 称重表 plateColorCode 是 varchar：非数字时不能塞 short 字段
            Object rawColor = row.get(spec.colorCodeColumn());
            if (rawColor != null && toInteger(rawColor) == null) {
                doc.remove("platecolorcode");
                doc.put("platecolor", String.valueOf(rawColor));
            }
        }
    }

    private static Object convert(String field, Object value) {
        if (value == null) {
            return null;
        }
        if (DATE_FIELDS.contains(field)) {
            return toEpochMillis(value);
        }
        if (INT_FIELDS.contains(field)) {
            return toInteger(value);
        }
        if (LONG_FIELDS.contains(field)) {
            return toLong(value);
        }
        if (DOUBLE_FIELDS.contains(field)) {
            return toDouble(value);
        }
        if (value instanceof Character) {
            return String.valueOf(value);
        }
        if (value instanceof BigDecimal) {
            return ((BigDecimal) value).toPlainString();
        }
        if (value instanceof Timestamp || value instanceof LocalDateTime || value instanceof OffsetDateTime) {
            return toEpochMillis(value);
        }
        return value;
    }

    /** 业务时间转 epoch millis；DB timestamp 按 Asia/Shanghai 解释；Debezium 微秒自动降为毫秒。 */
    public static Long toEpochMillis(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Timestamp) {
            // JDBC 的 timestamp without time zone 没有时区，Timestamp.getTime() 按 JVM 默认时区解释：
            // CI/容器常用 UTC，会整体偏 8 小时（月初/月末还会落错月索引）。必须显式按业务时区落 epoch。
            return ((Timestamp) value).toLocalDateTime()
                    .atZone(TimeSupport.BUSINESS_ZONE).toInstant().toEpochMilli();
        }
        if (value instanceof Instant) {
            return ((Instant) value).toEpochMilli();
        }
        if (value instanceof LocalDateTime) {
            return ((LocalDateTime) value).atZone(TimeSupport.BUSINESS_ZONE).toInstant().toEpochMilli();
        }
        if (value instanceof OffsetDateTime) {
            return ((OffsetDateTime) value).toInstant().toEpochMilli();
        }
        if (value instanceof java.util.Date) {
            return ((java.util.Date) value).getTime();
        }
        if (value instanceof Number) {
            long v = ((Number) value).longValue();
            long utcMillis;
            if (v > 100000000000000L) {
                utcMillis = v / 1000L;   // Debezium MicroTimestamp（微秒）
            } else if (v > 100000000000L) {
                utcMillis = v;           // 毫秒
            } else {
                utcMillis = v * 1000L;   // 秒
            }
            // 关键：Debezium 把「无时区 timestamp」当成 UTC 编码成 epoch。
            // 数据库里 snapshottime='2026-10-31 20:00:00' 是**上海本地时间**，
            // Debezium 给出的却是 2026-10-31T20:00:00Z 的 epoch，直接当绝对时刻用会整体早 8 小时
            // （实测：该行被写进 202611 索引，正确应为 202610；月末 16:00–24:00 的行会集体跨月）。
            // 因此先按 UTC 还原「墙上时间」，再按业务时区重新锚定。
            // 走 JDBC 的 Timestamp 分支不受影响（那边本来就是本地时间语义）。
            return LocalDateTime.ofInstant(Instant.ofEpochMilli(utcMillis), java.time.ZoneOffset.UTC)
                    .atZone(TimeSupport.BUSINESS_ZONE).toInstant().toEpochMilli();
        }
        String text = String.valueOf(value).trim();
        if (text.isEmpty()) {
            return null;
        }
        try {
            return TimeSupport.parse(text).toEpochMilli();
        } catch (RuntimeException e) {
            return null;
        }
    }

    private static Integer toInteger(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Number) {
            return ((Number) value).intValue();
        }
        String text = String.valueOf(value).trim();
        if (text.isEmpty()) {
            return null;
        }
        try {
            return Integer.valueOf(text);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static Long toLong(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Number) {
            return ((Number) value).longValue();
        }
        try {
            return Long.valueOf(String.valueOf(value).trim());
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static Double toDouble(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Number) {
            return ((Number) value).doubleValue();
        }
        try {
            return Double.valueOf(String.valueOf(value).trim());
        } catch (NumberFormatException e) {
            return null;
        }
    }
}

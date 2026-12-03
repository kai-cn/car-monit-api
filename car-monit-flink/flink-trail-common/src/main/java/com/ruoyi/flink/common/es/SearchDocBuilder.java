/*
 * @description ES 检索文档构建器。GaussDB 是唯一真相，ES 只保存「查询条件 + 展示字段」的摘要，
 *              不保存 trailpoints、图片路径等大字段。本类把三张核心表（门架抓拍、收费流水、
 *              轨迹）的原始行映射成统一文档结构，供 Outbox 负载、ES 回灌、对账三条路径复用，
 *              避免写入链路与查询链路各写一套字段名造成口径漂移。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.common.es;

import com.ruoyi.flink.common.plate.PlateNormalizer;
import com.ruoyi.flink.common.time.TimeSupport;

import java.math.BigDecimal;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;

/**
 * 三张核心表的 ES 文档构建（无状态、线程安全）。
 *
 * <p>字段命名与 {@code 高速公路车辆监测系统-8亿级流水查询-独立架构设计} §5.2 一致：
 * 车牌统一 {@code plate_norm}，业务时间按表区分（{@code snapshottime}/{@code transtime}/{@code extime}），
 * 五个维度名称同时保存编码与名称快照——编码用于精确下推，名称快照用于展示与历史名称回溯。</p>
 *
 * <p>本类只做「取值 + 归一」，不做字典解析：名称字段直接取 ODS 行里的快照值，
 * 取不到时留空，由查询侧按编码回查码表，绝不在写入侧伪造名称。</p>
 */
public final class SearchDocBuilder {

    /** 门架抓拍流水索引族。 */
    public static final String TABLE_SNAPSHOT = "snapshot_flow";
    /** 收费流水索引族。 */
    public static final String TABLE_FEE = "fee_records";
    /** 轨迹索引族。 */
    public static final String TABLE_TRAIL = "trail_fitting";

    /** 需要进入 ES 的物理表 → 索引族。其它 5 类流水只入 ODS，不进 ES（设计 §5.2 只索引三张 8 亿级表）。 */
    private static final Map<String, String> TABLE_FAMILY = new LinkedHashMap<String, String>();

    static {
        TABLE_FAMILY.put("ods_rt_szdn_snapshot_flow_addcode", TABLE_SNAPSHOT);
        TABLE_FAMILY.put("ods_lwzxsfsj_fee_records_01", TABLE_FEE);
        TABLE_FAMILY.put("zdata_trail_fitting", TABLE_TRAIL);
    }

    private final PlateNormalizer plateNormalizer = new PlateNormalizer(false);

    /**
     * 物理表是否需要同步到 ES。
     *
     * @param physicalTable 物理表名（可带 schema 前缀）
     */
    public static boolean isIndexedTable(String physicalTable) {
        return familyOf(physicalTable) != null;
    }

    /**
     * 物理表 → 索引族；不在白名单返回 {@code null}。
     */
    public static String familyOf(String physicalTable) {
        if (physicalTable == null) {
            return null;
        }
        String name = physicalTable.trim().toLowerCase(Locale.ROOT);
        int dot = name.lastIndexOf('.');
        if (dot >= 0) {
            name = name.substring(dot + 1);
        }
        return TABLE_FAMILY.get(name);
    }

    /**
     * 构建检索文档。
     *
     * @param physicalTable 物理表名（决定字段映射）
     * @param row           原始行，键为列名（大小写不敏感）
     * @return 有序文档；表不在白名单时返回 {@code null}
     */
    public Map<String, Object> build(String physicalTable, Map<String, Object> row) {
        String family = familyOf(physicalTable);
        if (family == null || row == null) {
            return null;
        }
        Map<String, Object> doc = new LinkedHashMap<String, Object>();
        if (TABLE_SNAPSHOT.equals(family)) {
            buildSnapshot(doc, row);
        } else if (TABLE_FEE.equals(family)) {
            buildFee(doc, row);
        } else {
            buildTrail(doc, row);
        }
        doc.put("source_table", physicalTable);
        return doc;
    }

    private void buildSnapshot(Map<String, Object> doc, Map<String, Object> row) {
        String plateRaw = str(row, "platenumber");
        doc.put("id", str(row, "big_id"));
        doc.put("table", TABLE_SNAPSHOT);
        doc.put("snapshottime", time(row, "snapshottime", "snapshottimeunix"));
        applyPlate(doc, plateRaw, str(row, "platecolorcode"));
        applyDimensions(doc, row);
        put(doc, "deviceip", str(row, "deviceip"));
        put(doc, "laneid", integer(row, "laneid"));
        put(doc, "direction", integer(row, "direction"));
        put(doc, "pileno", str(row, "pileno"));
        put(doc, "lon", decimal(row, "lon"));
        put(doc, "lat", decimal(row, "lat"));
        put(doc, "cartypecode", integer(row, "cartypecode"));
        doc.put("biz_time", doc.get("snapshottime"));
    }

    private void buildFee(Map<String, Object> doc, Map<String, Object> row) {
        String plateRaw = str(row, "vehicleplate");
        doc.put("id", str(row, "big_id"));
        doc.put("table", TABLE_FEE);
        doc.put("transtime", time(row, "transtime", null));
        applyPlate(doc, plateRaw, null);
        applyDimensions(doc, row);
        // 收费表本身没有机构/路段/门架名称列，只有 hex 编码；名称快照能取到就带上，取不到留空，
        // 查询侧按「码表 contains → 编码 terms」下推（设计 §4.2）。
        put(doc, "entime", time(row, "entime", null));
        put(doc, "entollstationhex", str(row, "entollstationhex"));
        put(doc, "gantryhex", str(row, "gantryhex"));
        put(doc, "fee", decimal(row, "fee"));
        put(doc, "payfee", decimal(row, "payfee"));
        put(doc, "axlecount", integer(row, "axlecount"));
        put(doc, "vehicleclass", str(row, "vehicleclass"));
        put(doc, "entollstationname", str(row, "entollstationname"));
        put(doc, "extollstationname", str(row, "extollstationname"));
        doc.put("biz_time", doc.get("transtime"));
    }

    private void buildTrail(Map<String, Object> doc, Map<String, Object> row) {
        String plateRaw = str(row, "envehicleid");
        doc.put("id", str(row, "cid"));
        doc.put("table", TABLE_TRAIL);
        doc.put("extime", time(row, "extime", null));
        applyPlate(doc, plateRaw, null);
        put(doc, "entime", time(row, "entime", null));
        put(doc, "entollstationid", str(row, "entollstationid"));
        put(doc, "extollstationid", str(row, "extollstationid"));
        put(doc, "entollstationname", str(row, "entollstationname"));
        put(doc, "extollstationname", str(row, "extollstationname"));
        put(doc, "trailtype", integer(row, "trailtype"));
        put(doc, "point_count", integer(row, "point_count"));
        put(doc, "envehicleid", plateRaw);
        put(doc, "exvehicleid", str(row, "exvehicleid"));
        doc.put("biz_time", doc.get("extime"));
    }

    /** 车牌三态：原文、规范化核心、颜色码；无法识别时保留原文并标记 invalid，不丢流水。 */
    private void applyPlate(Map<String, Object> doc, String plateRaw, String colorFromColumn) {
        PlateNormalizer.Plate plate = plateNormalizer.parse(plateRaw);
        doc.put("plate_raw", plateRaw);
        doc.put("plate_norm", plate.valid() ? plate.core() : normalizeFallback(plateRaw));
        doc.put("plate_core", plate.core());
        doc.put("plate_color_code", plate.colorCode() != null ? plate.colorCode() : colorFromColumn);
        doc.put("plate_parse_status", plate.valid() ? "OK" : "INVALID");
    }

    /** 名称/编码快照：编码用于精确过滤，名称用于展示与模糊检索。 */
    private void applyDimensions(Map<String, Object> doc, Map<String, Object> row) {
        put(doc, "org_code", str(row, "orgcode"));
        put(doc, "org_name", str(row, "orgname"));
        put(doc, "section_code", str(row, "sectioncode"));
        put(doc, "section_name", str(row, "sectionname"));
        put(doc, "road_code", str(row, "roadcode"));
        put(doc, "road_name", str(row, "roadname"));
        put(doc, "gantry_code", str(row, "gantrycode"));
        put(doc, "gantry_name", str(row, "gantryname"));
        put(doc, "toll_code", str(row, "tollcode"));
        put(doc, "toll_name", str(row, "tollname"));
    }

    /** 无法解析的车牌仍按「去空格 + 大写」入索引，保证「按原文片段」也能查到。 */
    private String normalizeFallback(String raw) {
        if (raw == null) {
            return null;
        }
        String text = raw.replace(" ", "").replace("　", "").trim().toUpperCase(Locale.ROOT);
        return text.isEmpty() ? null : text;
    }

    private void put(Map<String, Object> doc, String key, Object value) {
        if (value != null) {
            doc.put(key, value);
        }
    }

    /** 按列名取值，大小写不敏感（ODS 表列名大小写随厂商脚本变化）。 */
    private Object raw(Map<String, Object> row, String column) {
        if (column == null) {
            return null;
        }
        Object value = row.get(column);
        if (value != null) {
            return value;
        }
        value = row.get(column.toLowerCase(Locale.ROOT));
        if (value != null) {
            return value;
        }
        for (Map.Entry<String, Object> entry : row.entrySet()) {
            if (entry.getKey() != null && entry.getKey().equalsIgnoreCase(column)) {
                return entry.getValue();
            }
        }
        return null;
    }

    private String str(Map<String, Object> row, String column) {
        Object value = raw(row, column);
        if (value == null) {
            return null;
        }
        String text = String.valueOf(value).trim();
        return text.isEmpty() ? null : text;
    }

    private Integer integer(Map<String, Object> row, String column) {
        Object value = raw(row, column);
        if (value == null) {
            return null;
        }
        if (value instanceof Number) {
            return ((Number) value).intValue();
        }
        try {
            return Integer.valueOf(String.valueOf(value).trim());
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private Double decimal(Map<String, Object> row, String column) {
        Object value = raw(row, column);
        if (value == null) {
            return null;
        }
        if (value instanceof BigDecimal) {
            return ((BigDecimal) value).doubleValue();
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

    /**
     * 业务时间：优先 timestamp 列，其次 unix 秒列。
     *
     * @return ISO-8601 字符串（带 +08:00 偏移）；无法解析返回 {@code null}
     */
    private String time(Map<String, Object> row, String column, String unixColumn) {
        Object value = raw(row, column);
        Instant instant = null;
        if (value instanceof Timestamp) {
            instant = ((Timestamp) value).toInstant();
        } else if (value instanceof Instant) {
            instant = (Instant) value;
        } else if (value != null) {
            instant = TimeSupport.parse(String.valueOf(value));
        }
        if (instant == null && unixColumn != null) {
            Object unix = raw(row, unixColumn);
            if (unix instanceof Number) {
                long seconds = ((Number) unix).longValue();
                if (seconds > 100000000000L) {
                    seconds = seconds / 1000L;
                }
                if (seconds > 0) {
                    instant = Instant.ofEpochSecond(seconds);
                }
            }
        }
        return instant == null ? null : TimeSupport.formatPointTime(instant);
    }
}

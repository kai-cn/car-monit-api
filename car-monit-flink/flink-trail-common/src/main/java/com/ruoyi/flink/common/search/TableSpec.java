/*
 * @description 单表同步规格：逻辑表名、物理表、主键、业务时间列、目标索引前缀与字段投影。
 *              新增一张表只改 SearchTables 注册表，捕获/回灌/对账三处共用，避免字段映射漂移。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.search;

import java.util.Collections;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 一张表的 ES 同步规格（不可变）。
 */
public final class TableSpec {

    private final String logicalName;
    private final String physicalTable;
    private final String keyColumn;
    private final String timeColumn;
    private final String indexPrefix;
    private final String plateColumn;
    private final String colorCodeColumn;
    private final Map<String, String> fieldMap;
    private final List<String> passthroughFields;

    public TableSpec(String logicalName, String physicalTable, String keyColumn, String timeColumn,
                     String indexPrefix, String plateColumn, String colorCodeColumn,
                     Map<String, String> fieldMap, List<String> passthroughFields) {
        this.logicalName = logicalName;
        this.physicalTable = physicalTable;
        this.keyColumn = keyColumn;
        this.timeColumn = timeColumn;
        this.indexPrefix = indexPrefix;
        this.plateColumn = plateColumn;
        this.colorCodeColumn = colorCodeColumn;
        this.fieldMap = Collections.unmodifiableMap(new LinkedHashMap<String, String>(fieldMap));
        this.passthroughFields = Collections.unmodifiableList(new ArrayList<String>(passthroughFields));
    }

    public String logicalName() {
        return logicalName;
    }

    /** 不含 schema 的物理表名。 */
    public String physicalTable() {
        return physicalTable;
    }

    public String keyColumn() {
        return keyColumn;
    }

    public String timeColumn() {
        return timeColumn;
    }

    public String indexPrefix() {
        return indexPrefix;
    }

    /** 原始车牌列；为 null 表示该表没有车牌。 */
    public String plateColumn() {
        return plateColumn;
    }

    /** 颜色码列；为 null 表示颜色码只能从车牌后缀解析。 */
    public String colorCodeColumn() {
        return colorCodeColumn;
    }

    /** 物理列 → ES 字段（保持插入顺序，便于稳定序列化）。 */
    public Map<String, String> fieldMap() {
        return fieldMap;
    }

    /** 由上游 payload 直接透传的字段（如轨迹的 point_count/route_gantries），按文档字段名给出。 */
    public List<String> passthroughFields() {
        return passthroughFields;
    }

    public String indexFor(String yyyyMM) {
        return indexPrefix + "-" + yyyyMM;
    }

    @Override
    public String toString() {
        return logicalName + "(" + physicalTable + ")";
    }
}

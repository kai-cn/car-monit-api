/*
 * @description 表结构自省与 payload 映射。ODS 表有 40~120 列，且会随厂商/版本增列；
 *              把列清单硬编码在 Java 里必然随 DDL 漂移而失效。这里在作业启动时从
 *              information_schema 读取真实列，按「列名忽略大小写」匹配 payload，
 *              新增列自动兼容、缺失列自动置空，同时生成带类型转换的 INSERT 语句。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.jdbc;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * 单表结构快照。
 */
public class TableSchema {

    private static final Logger LOG = LoggerFactory.getLogger(TableSchema.class);

    /** 类型标签：COPY 写入器据此选择编码路径。 */
    public static final byte TAG_TEXT = 0;
    public static final byte TAG_BIGINT = 1;
    public static final byte TAG_INTEGER = 2;
    public static final byte TAG_SMALLINT = 3;
    public static final byte TAG_DOUBLE = 4;
    public static final byte TAG_NUMERIC = 5;
    public static final byte TAG_TIMESTAMP = 6;
    public static final byte TAG_BOOLEAN = 7;

    /** 列定义。 */
    public static class Column {
        private final String name;
        private final String dataType;
        private final boolean nullable;

        Column(String name, String dataType, boolean nullable) {
            this.name = name;
            this.dataType = dataType;
            this.nullable = nullable;
        }

        public String getName() {
            return name;
        }

        public String getDataType() {
            return dataType;
        }

        public boolean isNullable() {
            return nullable;
        }

        /** PostgreSQL/GaussDB 显式类型转换，避免 setString 写入整型列时报类型不匹配。 */
        public String castType() {
            String type = dataType.toLowerCase(Locale.ROOT);
            if (type.contains("timestamp")) {
                return "timestamp";
            }
            if (type.contains("double")) {
                return "double precision";
            }
            if (type.contains("numeric") || type.contains("decimal")) {
                return "numeric";
            }
            if (type.contains("bigint")) {
                return "bigint";
            }
            if (type.contains("smallint")) {
                return "smallint";
            }
            if (type.contains("integer")) {
                return "integer";
            }
            if (type.contains("boolean")) {
                return "boolean";
            }
            if (type.contains("date")) {
                return "date";
            }
            return "text";
        }

        /**
         * 列类型标签，供 COPY 写入器做快速分派（避免每列一次 {@link #castType()} 字符串匹配）。
         */
        public byte tag() {
            String type = dataType.toLowerCase(Locale.ROOT);
            if (type.contains("timestamp")) {
                return TAG_TIMESTAMP;
            }
            if (type.contains("double")) {
                return TAG_DOUBLE;
            }
            if (type.contains("numeric") || type.contains("decimal")) {
                return TAG_NUMERIC;
            }
            if (type.contains("bigint")) {
                return TAG_BIGINT;
            }
            if (type.contains("smallint")) {
                return TAG_SMALLINT;
            }
            if (type.contains("integer")) {
                return TAG_INTEGER;
            }
            if (type.contains("boolean")) {
                return TAG_BOOLEAN;
            }
            return TAG_TEXT;
        }
    }

    private final String schema;
    private final String table;
    private final List<Column> columns;
    private final Map<String, Column> byLowerName;
    private final String primaryKey;
    /** 列下标 → payload 槽位。COPY 热路径只做一次 int 取值，不做任何字符串查找。 */
    private final int[] columnSlots;
    /** 列下标 → 类型标签，见 {@link Column#castType()}。 */
    private final byte[] columnTags;

    private TableSchema(String schema, String table, List<Column> columns, String primaryKey) {
        this.schema = schema;
        this.table = table;
        this.columns = columns;
        this.primaryKey = primaryKey;
        this.byLowerName = new LinkedHashMap<String, Column>();
        PayloadLayout layout = PayloadLayout.of(table);
        this.columnSlots = new int[columns.size()];
        this.columnTags = new byte[columns.size()];
        for (int i = 0; i < columns.size(); i++) {
            Column column = columns.get(i);
            byLowerName.put(column.getName().toLowerCase(Locale.ROOT), column);
            // 先注册全部列：保证「表结构加载早于任何 payload」时槽位仍然稳定，
            // 且槽位号与列顺序一致，写行时按列顺序取值即可。
            this.columnSlots[i] = layout.register(column.getName());
            this.columnTags[i] = column.tag();
        }
    }

    /** 列下标 → payload 槽位。 */
    public int[] columnSlots() {
        return columnSlots;
    }

    /** 列下标 → 类型标签。 */
    public byte[] columnTags() {
        return columnTags;
    }

    /**
     * 读取表结构。
     *
     * @param primaryKey 幂等冲突键；为空表示不做 ON CONFLICT
     */
    public static TableSchema load(Connection conn, String schema, String table, String primaryKey) throws SQLException {
        List<Column> columns = new ArrayList<Column>();
        String sql = "SELECT column_name, data_type, is_nullable FROM information_schema.columns"
                + " WHERE table_schema = ? AND table_name = ? ORDER BY ordinal_position";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, schema);
            ps.setString(2, table);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    columns.add(new Column(rs.getString(1), rs.getString(2),
                            "YES".equalsIgnoreCase(rs.getString(3))));
                }
            }
        }
        if (columns.isEmpty()) {
            throw new SQLException("表不存在或没有列: " + schema + "." + table);
        }
        LOG.info("表结构加载 {}.{}: {} 列，冲突键={}", schema, table, columns.size(), primaryKey);
        return new TableSchema(schema, table, columns, primaryKey);
    }

    /** 生成带类型转换的幂等 INSERT。 */
    public String insertSql() {
        StringBuilder names = new StringBuilder();
        StringBuilder values = new StringBuilder();
        for (int i = 0; i < columns.size(); i++) {
            Column column = columns.get(i);
            if (i > 0) {
                names.append(',');
                values.append(',');
            }
            names.append('"').append(column.getName()).append('"');
            values.append("?::").append(column.castType());
        }
        StringBuilder sql = new StringBuilder("INSERT INTO ")
                .append(schema).append('.').append(table)
                .append(" (").append(names).append(") VALUES (").append(values).append(')');
        if (primaryKey != null && !primaryKey.isEmpty()) {
            sql.append(" ON CONFLICT (\"").append(primaryKey).append("\") DO NOTHING");
        }
        return sql.toString();
    }

    /** 生成 COPY 语句（列子集）。 */
    public String copySql() {
        StringBuilder names = new StringBuilder();
        for (int i = 0; i < columns.size(); i++) {
            if (i > 0) {
                names.append(',');
            }
            names.append('"').append(columns.get(i).getName()).append('"');
        }
        return "COPY " + schema + "." + table + " (" + names + ") FROM STDIN WITH (FORMAT text)";
    }

    /**
     * 按 payload 生成参数数组。列名大小写不敏感匹配，payload 缺失的列写 null。
     */
    public Object[] values(Map<String, Object> payload) {
        Object[] values = new Object[columns.size()];
        for (int i = 0; i < columns.size(); i++) {
            Column column = columns.get(i);
            Object value = payload.get(column.getName());
            if (value == null) {
                value = payload.get(column.getName().toLowerCase(Locale.ROOT));
            }
            if (value == null) {
                value = lookupIgnoreCase(payload, column.getName());
            }
            values[i] = normalize(value);
        }
        return values;
    }

    /** COPY text 格式下每列的可空文本值。 */
    public String[] textValues(Map<String, Object> payload) {
        Object[] values = values(payload);
        String[] texts = new String[values.length];
        for (int i = 0; i < values.length; i++) {
            texts[i] = values[i] == null ? null : String.valueOf(values[i]);
        }
        return texts;
    }

    private Object lookupIgnoreCase(Map<String, Object> payload, String name) {
        for (Map.Entry<String, Object> entry : payload.entrySet()) {
            if (entry.getKey().equalsIgnoreCase(name)) {
                return entry.getValue();
            }
        }
        return null;
    }

    private Object normalize(Object value) {
        if (value instanceof Map || value instanceof List) {
            return com.ruoyi.flink.common.util.Json.write(value);
        }
        return value;
    }

    public String getTable() {
        return table;
    }

    public List<Column> getColumns() {
        return columns;
    }

    public String getPrimaryKey() {
        return primaryKey;
    }
}

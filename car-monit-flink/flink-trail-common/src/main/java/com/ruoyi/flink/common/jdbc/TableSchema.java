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
import java.util.regex.Pattern;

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
    /** bytea 列：文本 COPY 写 \\xHEX，二进制 COPY 写原始字节。 */
    public static final byte TAG_BYTEA = 8;
    /** uuid 列：文本 COPY 写标准字符串，二进制 COPY 写 16 字节原始值。 */
    public static final byte TAG_UUID = 9;
    /** jsonb 列：二进制 COPY 需在 UTF-8 JSON 文本前加 1 字节版本号 0x01。 */
    public static final byte TAG_JSONB = 10;

    /** 列定义。 */
    public static class Column {
        private final String name;
        private final String dataType;
        private final boolean nullable;
        /** varchar/char 的最大字符数；-1 表示不限长（text 等）。 */
        private final int maxLength;
        /** numeric 的小数位数；非 numeric 列为 -1。二进制 COPY 编码必须知道 scale。 */
        private final int numericScale;
        private final String nameLower;
        private final String typeLower;

        private static final Pattern UUID_PATTERN =
                Pattern.compile("^(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[0-9a-fA-F]{32})$");

        Column(String name, String dataType, boolean nullable) {
            this(name, dataType, nullable, -1, -1);
        }

        Column(String name, String dataType, boolean nullable, int declaredMaxLength) {
            this(name, dataType, nullable, declaredMaxLength, -1);
        }

        Column(String name, String dataType, boolean nullable, int declaredMaxLength, int numericScale) {
            this.name = name;
            this.dataType = dataType;
            this.nullable = nullable;
            this.maxLength = declaredMaxLength > 0 ? declaredMaxLength : parseMaxLength(dataType);
            this.numericScale = numericScale;
            this.nameLower = name == null ? null : name.toLowerCase(Locale.ROOT);
            this.typeLower = dataType == null ? "" : dataType.toLowerCase(Locale.ROOT);
        }

        /** 解析 character varying(n)/varchar(n)/char(n) 的 n；解析不出返回 -1。 */
        private static int parseMaxLength(String type) {
            String lower = type == null ? "" : type.toLowerCase(Locale.ROOT);
            if (!(lower.startsWith("character varying") || lower.startsWith("varchar")
                    || lower.startsWith("character(") || lower.startsWith("char(")
                    || lower.startsWith("bpchar"))) {
                return -1;
            }
            int left = lower.indexOf('(');
            int right = lower.indexOf(')');
            if (left < 0 || right <= left) {
                return -1;
            }
            try {
                return Integer.parseInt(lower.substring(left + 1, right).trim());
            } catch (NumberFormatException e) {
                return -1;
            }
        }

        public String getName() {
            return name;
        }

        public String getDataType() {
            return dataType;
        }

        /** numeric 小数位数；非 numeric 列返回 -1。 */
        public int getNumericScale() {
            return numericScale;
        }

        /** 是否为数组列（information_schema 报 {@code ARRAY}）。 */
        public boolean isArray() {
            return dataType != null && dataType.equalsIgnoreCase("ARRAY");
        }

        /**
         * 入库前单列预校验：返回 null 表示合法，否则返回原因。
         * 规则从宽：只拦截「数据库必然拒绝或必然产生语义损坏」的值；
         * 处于灰色地带的（如时间格式变体）放行给数据库精确把关。
         */
        public String validate(Object value) {
            if (value == null) {
                return nullable ? null : "非空列[" + name + "]值缺失";
            }
            String t0 = typeLower;
            if (t0.contains("bytea")) {
                return value instanceof byte[] ? null : "二进制列[" + name + "]收到非 byte[] 值";
            }
            if (t0.equals("uuid")) {
                if (value instanceof String && UUID_PATTERN.matcher((String) value).matches()) {
                    return null;
                }
                return "UUID列[" + name + "]收到非法 UUID: " + String.valueOf(value);
            }
            if (t0.equals("jsonb") || t0.equals("json")) {
                return null;
            }
            // 长度预校验：varchar(n) 超长会让 PostgreSQL 拒绝整批，且毒丸会在 checkpoint
            // 回放时反复出现。文本列按字符数比较（与 PostgreSQL varchar 语义一致）。
            if (maxLength > 0) {
                int vlen = value instanceof CharSequence ? ((CharSequence) value).length()
                        : String.valueOf(value).length();
                if (vlen > maxLength) {
                    return "文本列[" + name + "]超长: " + vlen + " > " + maxLength;
                }
            }
            String type = typeLower;
            if (type.contains("bigint")) {
                return integralError(value, null, null);
            }
            if (type.contains("integer")) {
                return integralError(value, (long) Integer.MIN_VALUE, (long) Integer.MAX_VALUE);
            }
            if (type.contains("smallint")) {
                return integralError(value, (long) Short.MIN_VALUE, (long) Short.MAX_VALUE);
            }
            if (type.contains("numeric") || type.contains("decimal")
                    || type.contains("double")) {
                return decimalError(value);
            }
            if (type.contains("timestamp")) {
                return timeLikeError(value);
            }
            if (type.contains("date") && !type.contains("timestamp")) {
                return timeLikeError(value);
            }
            if (type.contains("boolean")) {
                return booleanError(value);
            }
            return null;
        }

        private String integralError(Object value, Long floor, Long ceiling) {
            if (value instanceof Number) {
                return checkIntegralRange(((Number) value).longValue(), floor, ceiling);
            }
            String s = String.valueOf(value).trim();
            if (s.isEmpty()) {
                return "整型列[" + name + "]收到空白值";
            }
            try {
                return checkIntegralRange(new java.math.BigDecimal(s).longValueExact(), floor, ceiling);
            } catch (ArithmeticException | NumberFormatException e) {
                return "整型列[" + name + "]收到非整数: " + abbreviate(s);
            }
        }

        private String checkIntegralRange(long v, Long floor, Long ceiling) {
            if ((floor != null && v < floor) || (ceiling != null && v > ceiling)) {
                return "整型列[" + name + "]值越界: " + v;
            }
            return null;
        }

        private String decimalError(Object value) {
            if (value instanceof Number) {
                return null;
            }
            String s = String.valueOf(value).trim();
            if (s.isEmpty()) {
                return "数值列[" + name + "]收到空白值";
            }
            try {
                new java.math.BigDecimal(s);
                return null;
            } catch (NumberFormatException e) {
                return "数值列[" + name + "]收到非数值: " + abbreviate(s);
            }
        }

        /** 时间类列：仅拦截「首字符非数字」的明显垃圾（如 'abc'）；格式变体交给数据库。 */
        private String timeLikeError(Object value) {
            if (value instanceof java.util.Date || value instanceof java.time.temporal.Temporal) {
                return null;
            }
            String s = String.valueOf(value).trim();
            if (s.isEmpty() || !Character.isDigit(s.charAt(0))) {
                return "时间列[" + name + "]收到非法时间值: " + abbreviate(s);
            }
            return null;
        }

        private String booleanError(Object value) {
            if (value instanceof Boolean) {
                return null;
            }
            String s = String.valueOf(value).trim().toLowerCase(Locale.ROOT);
            if (s.isEmpty() || "true".equals(s) || "false".equals(s)
                    || "t".equals(s) || "f".equals(s) || "1".equals(s) || "0".equals(s)) {
                return null;
            }
            return "布尔列[" + name + "]收到非法布尔值: " + abbreviate(s);
        }

        private String abbreviate(String s) {
            return s.length() <= 32 ? s : s.substring(0, 32) + "...";
        }

        public boolean isNullable() {
            return nullable;
        }

        /** PostgreSQL/GaussDB 显式类型转换，避免 setString 写入整型列时报类型不匹配。 */
        public String castType() {
            String type = dataType.toLowerCase(Locale.ROOT);
            if (type.contains("bytea")) {
                return "bytea";
            }
            if (type.contains("jsonb") || type.equals("json")) {
                return "jsonb";
            }
            if (type.equals("uuid")) {
                return "uuid";
            }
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
            if (type.contains("bytea")) {
                return TAG_BYTEA;
            }
            if (type.equals("uuid")) {
                return TAG_UUID;
            }
            if (type.contains("jsonb")) {
                return TAG_JSONB;
            }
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
    /**
     * 分区键列名（单列 RANGE 分区）；普通表为 null。
     * <p>有分区键时，幂等删除必须带 {@code 分区键 >= 热区下界}，让优化器把 columnar 历史分区裁掉。
     */
    private final String partitionColumn;
    /**
     * 能否用 {@code ON CONFLICT}：仅当父表上存在只含冲突键的唯一索引。
     * <p>分区表要求唯一索引覆盖分区键，而 Citus columnar 分区根本不支持唯一索引，
     * 于是「列存历史 + 行存热区」的表一律为 false —— 必须退回 DELETE + INSERT。
     */
    private final boolean upsertSupported;
    /** 热区下界（最早的 heap 分区起点）；无 heap 分区或非分区表为 null。 */
    private final java.sql.Timestamp hotFloor;
    /** 列下标 → payload 槽位。COPY 热路径只做一次 int 取值，不做任何字符串查找。 */
    private final int[] columnSlots;
    /** 列下标 → 类型标签，见 {@link Column#castType()}。 */
    private final byte[] columnTags;

    private TableSchema(String schema, String table, List<Column> columns, String primaryKey) {
        this(schema, table, columns, primaryKey, null, true, null);
    }

    private TableSchema(String schema, String table, List<Column> columns, String primaryKey,
                        String partitionColumn, boolean upsertSupported, java.sql.Timestamp hotFloor) {
        this.schema = schema;
        this.table = table;
        this.columns = columns;
        this.primaryKey = primaryKey;
        this.partitionColumn = partitionColumn;
        this.upsertSupported = upsertSupported;
        this.hotFloor = hotFloor;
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

    /** 测试与自省用：不经数据库直接组装列清单。 */
    static TableSchema of(String schema, String table, List<Column> columns, String primaryKey) {
        return new TableSchema(schema, table, columns, primaryKey);
    }

    /**
     * 入库前类型预校验（BUG-06 第一层）。values 与 {@link #values(Map)} 的列顺序一致。
     *
     * <p>目的：类型垃圾（如 <code>big_id</code> 收到非数字串）在进数据库<b>之前</b>就被隔离，
     * 而不是依赖 <code>executeBatch</code> 报错才发现——后者会拖垮整批 200 条正常流水，
     * 且 checkpoint 回放必然复发。预校验只拦截「明显非法」的值；精确校验仍由数据库把关，
     * 被库拒绝的记录走逐条隔离 + DLQ（sink 侧职责）。</p>
     *
     * @return null 表示全部合法；否则返回首条错误（列名 + 原因）
     */
    public String validate(Object[] values) {
        if (values == null) {
            return null;
        }
        int n = Math.min(values.length, columns.size());
        for (int i = 0; i < n; i++) {
            String err = columns.get(i).validate(values[i]);
            if (err != null) {
                return err;
            }
        }
        return null;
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
        String sql = "SELECT column_name, data_type, is_nullable, character_maximum_length, numeric_scale"
                + " FROM information_schema.columns"
                + " WHERE table_schema = ? AND table_name = ? ORDER BY ordinal_position";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, schema);
            ps.setString(2, table);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    int maxLength = rs.getInt(4);
                    if (rs.wasNull()) {
                        maxLength = -1;
                    }
                    int scale = rs.getInt(5);
                    if (rs.wasNull()) {
                        scale = -1;
                    }
                    columns.add(new Column(rs.getString(1), rs.getString(2),
                            "YES".equalsIgnoreCase(rs.getString(3)), maxLength, scale));
                }
            }
        }
        if (columns.isEmpty()) {
            throw new SQLException("表不存在或没有列: " + schema + "." + table);
        }
        String partitionColumn = null;
        boolean upsert = false;
        java.sql.Timestamp hotFloor = null;
        if (primaryKey != null && !primaryKey.isEmpty()) {
            partitionColumn = queryPartitionColumn(conn, schema, table);
            upsert = hasSingleColumnUniqueIndex(conn, schema, table, primaryKey);
            if (partitionColumn != null) {
                hotFloor = queryHotFloor(conn, schema, table);
            }
        }
        LOG.info("表结构加载 {}.{}: {} 列，冲突键={}，分区键={}，ON CONFLICT={}，热区下界={}",
                schema, table, columns.size(), primaryKey, partitionColumn, upsert, hotFloor);
        return new TableSchema(schema, table, columns, primaryKey, partitionColumn, upsert, hotFloor);
    }

    /**
     * 目标库是否存在 {@code pg_partitioned_table}（PostgreSQL 10+ 的声明式分区目录）。
     * openGauss 用的是 Oracle 风格分区，没有这个目录，查询会直接报错（BUG-27）。
     * 结果按库缓存一次，避免每张表都刷一条 WARN。
     */
    private static final java.util.Map<String, Boolean> HAS_PARTITIONED_TABLE_CACHE =
            new java.util.concurrent.ConcurrentHashMap<String, Boolean>();

    private static boolean hasPartitionedTable(Connection conn) {
        String key;
        try {
            key = conn.getMetaData().getURL();
        } catch (SQLException e) {
            key = "default";
        }
        Boolean cached = HAS_PARTITIONED_TABLE_CACHE.get(key);
        if (cached != null) {
            return cached;
        }
        boolean exists = false;
        try (java.sql.Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery(
                     "SELECT 1 FROM pg_class WHERE relname = 'pg_partitioned_table' LIMIT 1")) {
            exists = rs.next();
        } catch (SQLException e) {
            LOG.info("目标库不支持声明式分区目录探测（{}），按「无分区键」处理", e.getMessage());
        }
        HAS_PARTITIONED_TABLE_CACHE.put(key, exists);
        if (!exists) {
            LOG.info("目标库无 pg_partitioned_table（openGauss/GaussDB），分区键统一按 null 处理");
        }
        return exists;
    }

    /** 分区键（单列 RANGE）；普通表返回 null。 */
    private static String queryPartitionColumn(Connection conn, String schema, String table) {
        if (!hasPartitionedTable(conn)) {
            // openGauss：没有声明式分区目录，但有 pg_partition（Oracle 风格分区）。
            // parttype='r' 是分区表根节点，partkey 是分区列的 attnum（实测为整数）。
            // 拿到分区键后，DELETE 才能带上 `分区键 >= ?` 让优化器做分区裁剪（BUG-28）。
            String ogSql = "SELECT a.attname FROM pg_partition p"
                    + "  JOIN pg_class c ON c.oid = p.parentid"
                    + "  JOIN pg_namespace n ON n.oid = c.relnamespace"
                    + "  JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = p.partkey"
                    + " WHERE n.nspname = ? AND c.relname = ? AND p.parttype = 'r' LIMIT 1";
            try (PreparedStatement ps = conn.prepareStatement(ogSql)) {
                ps.setString(1, schema);
                ps.setString(2, table);
                try (ResultSet rs = ps.executeQuery()) {
                    String col = rs.next() ? rs.getString(1) : null;
                    if (col != null) {
                        LOG.info("openGauss 分区键 {}.{} -> {}（pg_partition）", schema, table, col);
                    }
                    return col;
                }
            } catch (SQLException e) {
                LOG.debug("openGauss 分区键探测失败 {}.{}: {}", schema, table, e.getMessage());
                return null;
            }
        }
        String sql = "SELECT a.attname FROM pg_partitioned_table pt"
                + "  JOIN pg_class c ON c.oid = pt.partrelid"
                + "  JOIN pg_namespace n ON n.oid = c.relnamespace"
                + "  JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = ANY(pt.partattrs)"
                + " WHERE n.nspname = ? AND c.relname = ? LIMIT 1";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, schema);
            ps.setString(2, table);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? rs.getString(1) : null;
            }
        } catch (SQLException e) {
            LOG.warn("读取分区键失败 {}.{}: {}", schema, table, e.getMessage());
            return null;
        }
    }

    /** 父表上是否存在「只含该列」的有效唯一索引（ON CONFLICT 的硬前提）。 */
    private static boolean hasSingleColumnUniqueIndex(Connection conn, String schema, String table, String column) {
        String sql = "SELECT 1 FROM pg_index i"
                + "  JOIN pg_class c ON c.oid = i.indrelid"
                + "  JOIN pg_namespace n ON n.oid = c.relnamespace"
                + "  JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = ?"
                + " WHERE n.nspname = ? AND c.relname = ? AND i.indisunique AND i.indisvalid"
                + "   AND i.indnkeyatts = 1 AND a.attnum = ANY(i.indkey) LIMIT 1";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, column);
            ps.setString(2, schema);
            ps.setString(3, table);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next();
            }
        } catch (SQLException e) {
            LOG.warn("探测唯一索引失败 {}.{}: {}", schema, table, e.getMessage());
            return false;
        }
    }

    /**
     * 可删除区间的下界（兜底）。
     *
     * <p>PostgreSQL：取最早 heap 分区的下界（列存历史分区不可删，删了也没用）。
     * openGauss：没有 {@code pg_inherits.relpartbound} 可解析，改用「当前时间 − 192h」
     * 作为下界——足以覆盖 Kafka 回放窗口内的重复事件，同时让 DELETE 能裁掉更早的月分区。
     * 取 192h 与 {@code TrailFittingJdbcSink} 的删除窗口保持一致。</p>
     */
    private static java.sql.Timestamp queryHotFloor(Connection conn, String schema, String table) {
        if (!hasPartitionedTable(conn)) {
            java.sql.Timestamp floor = new java.sql.Timestamp(
                    System.currentTimeMillis() - 192L * 3600L * 1000L);
            LOG.info("openGauss 分区表 {}.{} 的可删除下界取当前时间-192h: {}",
                    schema, table, floor);
            return floor;
        }
        return queryPgHotFloor(conn, schema, table);
    }

    private static java.sql.Timestamp queryPgHotFloor(Connection conn, String schema, String table) {
        String sql = "SELECT min(substring(pg_get_expr(c.relpartbound, c.oid)"
                + "            from 'FROM \\(''([^'']+)''\\)')::timestamp)"
                + "  FROM pg_inherits i"
                + "  JOIN pg_class c ON c.oid = i.inhrelid"
                + "  JOIN pg_class p ON p.oid = i.inhparent"
                + "  JOIN pg_namespace n ON n.oid = p.relnamespace"
                + " WHERE n.nspname = ? AND p.relname = ?"
                + "   AND c.relam <> (SELECT oid FROM pg_am WHERE amname = 'columnar')"
                + "   AND pg_get_expr(c.relpartbound, c.oid) LIKE 'FOR VALUES FROM (%'";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, schema);
            ps.setString(2, table);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? rs.getTimestamp(1) : null;
            }
        } catch (SQLException e) {
            LOG.warn("读取热区下界失败 {}.{}: {}", schema, table, e.getMessage());
            return null;
        }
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
        if (upsertSupported && primaryKey != null && !primaryKey.isEmpty()) {
            sql.append(" ON CONFLICT (\"").append(primaryKey).append("\") DO NOTHING");
        }
        return sql.toString();
    }

    /**
     * 幂等删除语句：{@code DELETE FROM t WHERE pk = ? [AND 分区键 >= ?]}。
     * <p>只在 {@link #upsertSupported()} 为 false 时使用（列存历史分区无法建唯一索引）。
     * 带分区键条件是为了让优化器裁掉 columnar 分区——columnar 连 DELETE 都会直接报错。
     */
    public String deleteSql() {
        StringBuilder sql = new StringBuilder("DELETE FROM ")
                .append(schema).append('.').append(table)
                .append(" WHERE \"").append(primaryKey).append("\" = ?");
        if (partitionColumn != null && !partitionColumn.isEmpty()) {
            sql.append(" AND \"").append(partitionColumn).append("\" >= ?");
        }
        return sql.toString();
    }

    /** 主键列在本表列清单中的下标；找不到返回 -1。 */
    public int primaryKeyIndex() {
        if (primaryKey == null) {
            return -1;
        }
        for (int i = 0; i < columns.size(); i++) {
            if (columns.get(i).getName().equalsIgnoreCase(primaryKey)) {
                return i;
            }
        }
        return -1;
    }

    public String getPartitionColumn() {
        return partitionColumn;
    }

    public boolean upsertSupported() {
        return upsertSupported;
    }

    public java.sql.Timestamp getHotFloor() {
        return hotFloor;
    }

    /** 生成 COPY 语句（列子集，text 协议）。 */
    public String copySql() {
        return copySql(false);
    }

    /**
     * 生成 COPY 语句。
     *
     * @param binary {@code true} 走 {@code FORMAT binary}：服务端不再做文本解析，
     *               客户端也不再做数值/时间格式化，是造数吞吐的主要优化项
     */
    public String copySql(boolean binary) {
        return copySql(binary, false);
    }

    /**
     * 生成 COPY 语句。
     *
     * @param binary {@code true} 走 {@code FORMAT binary}
     * @param freeze {@code true} 追加 {@code FREEZE}：要求表在当前事务内被 TRUNCATE/CREATE，
     *               可跳过 WAL 与提交后的 hint-bit 写入，是造数吞吐的最高档位；
     *               代价是「单事务 + 表必须先清空」，崩溃即全丢，只适合基准与可重跑场景
     */
    public String copySql(boolean binary, boolean freeze) {
        StringBuilder names = new StringBuilder();
        for (int i = 0; i < columns.size(); i++) {
            if (i > 0) {
                names.append(',');
            }
            names.append('"').append(columns.get(i).getName()).append('"');
        }
        return "COPY " + schema + "." + table + " (" + names + ") FROM STDIN WITH (FORMAT "
                + (binary ? "binary" : "text") + (freeze ? ", FREEZE" : "") + ")";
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
                value = payload.get(column.nameLower);
            }
            if (value == null) {
                value = lookupIgnoreCase(payload, column.getName());
            }
            values[i] = normalize(value);
        }
        return values;
    }

    /**
     * 热路径精确取值：payload 键已保证是精确小写列名（如 Opt2OdsMapper 生成的 row.main/row.ext），
     * 跳过每列 toLowerCase 分配和 NULL 列的 equalsIgnoreCase 全 Map 扫描。
     */
    public Object[] valuesExactLower(Map<String, Object> payload) {
        Object[] values = new Object[columns.size()];
        for (int i = 0; i < columns.size(); i++) {
            Object value = payload.get(columns.get(i).nameLower);
            values[i] = (value instanceof Map || value instanceof List) ? com.ruoyi.flink.common.util.Json.write(value) : value;
        }
        return values;
    }

    /** 按列声明的 varchar(n) 最大长度截断超长文本，避免批量 INSERT 因超长整批失败。 */
    public Object[] fitLength(Object[] values) {
        if (values == null) {
            return null;
        }
        for (int i = 0; i < Math.min(values.length, columns.size()); i++) {
            Object v = values[i];
            Column c = columns.get(i);
            if (v instanceof String && c.maxLength > 0 && ((String) v).length() > c.maxLength) {
                values[i] = ((String) v).substring(0, c.maxLength);
            }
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

    public String getSchema() {
        return schema;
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

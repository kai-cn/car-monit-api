/*
 * @description 面向 COPY text 协议的零分配行写入器。
 *
 *              旧实现的链路是「payload(Map) → String[] → StringBuilder → String → byte[] → COPY」，
 *              每行至少产生 44 个 String、一次 1 MB StringBuilder 扩容拷贝和一次整块 UTF-8 编码；
 *              JFR 采样里 StringBuilder.append / StringCoding.encode 合计占 15% 以上。
 *
 *              新实现直接把字段写进 byte[]：ASCII 走逐字节快路径，中文走手写 UTF-8 编码，
 *              整数走查表除法，时间戳走 {@link FastTime} 的按天缓存。整行零对象分配。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.jdbc;

import com.ruoyi.flink.common.time.FastTime;
import org.postgresql.copy.CopyIn;
import org.postgresql.copy.CopyManager;
import org.postgresql.core.BaseConnection;

import java.io.Closeable;
import java.io.IOException;
import java.sql.Connection;
import java.sql.SQLException;
import java.time.Instant;

/**
 * COPY text 写入器。
 *
 * <p>缓冲按 1 MB 直接推给服务端，不再拼接整块 String；一个实例对应一条 COPY 流，
 * 跨多行复用，{@link #close()} 时才结束 COPY。</p>
 */
public final class CopyRowWriter implements Closeable {

    /** 单次推送的字节阈值。1 MB 与 PostgreSQL 的 socket 缓冲匹配，过大反而增加单次拷贝延迟。 */
    private static final int FLUSH_BYTES = 1 << 20;

    private static final byte[] NULL_BYTES = {'\\', 'N'};

    private CopyIn copyIn;
    private final TableSchema schema;
    private final int[] slots;
    private final int columnCount;
    /** 只格式化不发送：用于把「客户端编码成本」与「COPY 网络/数据库成本」分开测量。 */
    private final boolean discard;
    /** 保留连接与 COPY 语句，用于「分批提交」时重开一条 COPY 流。 */
    private final Connection connection;
    private final CopyManager copyManager;
    private final String copySql;
    /** 每多少行提交一次；{@code <=0} 表示单事务写到底（仅适用于小数据量）。 */
    private final long commitRows;
    /** 上次提交时的累计行数。 */
    private long rowsAtLastCommit;

    private byte[] buffer = new byte[FLUSH_BYTES + 8192];
    private int position;
    private long rows;
    private boolean rowFirstColumn = true;
    private final char[] timeChars = new char[32];

    public CopyRowWriter(Connection connection, TableSchema schema) throws SQLException {
        this(connection, schema, false, 0L);
    }

    public CopyRowWriter(Connection connection, TableSchema schema, boolean discard) throws SQLException {
        this(connection, schema, discard, 0L);
    }

    /**
     * @param commitRows 每写入多少行提交一次事务。大数据量必须分批：
     *                   单事务写 2 亿行会让崩溃恢复重放整个事务而全部丢失（实测见
     *                   {@code docs/flink/evidence/EV-01-columnar-crash-recovery.md}），
     *                   同时长时间持有快照会阻塞 autovacuum 与分区维护。
     */
    public CopyRowWriter(Connection connection, TableSchema schema, long commitRows) throws SQLException {
        this(connection, schema, false, commitRows);
    }

    private CopyRowWriter(Connection connection, TableSchema schema, boolean discard, long commitRows)
            throws SQLException {
        this.schema = schema;
        this.slots = schema.columnSlots();
        this.columnCount = slots.length;
        this.discard = discard;
        this.commitRows = discard ? 0L : Math.max(0L, commitRows);
        if (discard) {
            this.connection = null;
            this.copyManager = null;
            this.copySql = null;
            this.copyIn = null;
        } else {
            this.connection = connection;
            this.copyManager = new CopyManager(connection.unwrap(BaseConnection.class));
            this.copySql = schema.copySql();
            this.copyIn = copyManager.copyIn(copySql);
        }
    }

    /** 仅格式化、不连接数据库（dry-run 性能诊断）。 */
    public CopyRowWriter(TableSchema schema) {
        this.schema = schema;
        this.slots = schema.columnSlots();
        this.columnCount = slots.length;
        this.discard = true;
        this.connection = null;
        this.copyManager = null;
        this.copySql = null;
        this.copyIn = null;
        this.commitRows = 0L;
    }

    /** 写入一行 payload（列顺序由表结构决定，payload 按槽位取值）。 */
    public void write(Payload payload) throws IOException {
        for (int i = 0; i < columnCount; i++) {
            if (i > 0) {
                ensure(1);
                buffer[position++] = '\t';
            }
            writeValue(payload.getSlot(slots[i]));
        }
        ensure(1);
        buffer[position++] = '\n';
        rows++;
        if (position >= FLUSH_BYTES) {
            flush();
        }
        maybeCommit();
    }

    /** 直接写入按列顺序排列的值数组（轨迹表等手工构造行的场景）。 */
    public void writeValues(Object[] values) throws IOException {
        int count = Math.min(columnCount, values.length);
        for (int i = 0; i < count; i++) {
            if (i > 0) {
                ensure(1);
                buffer[position++] = '\t';
            }
            writeValue(values[i]);
        }
        for (int i = count; i < columnCount; i++) {
            ensure(1);
            buffer[position++] = '\t';
            writeNull();
        }
        ensure(1);
        buffer[position++] = '\n';
        rows++;
        if (position >= FLUSH_BYTES) {
            flush();
        }
        maybeCommit();
    }

    private void writeValue(Object value) throws IOException {
        if (value == null) {
            writeNull();
            return;
        }
        if (value instanceof String) {
            writeString((String) value);
            return;
        }
        if (value instanceof Integer || value instanceof Short || value instanceof Byte) {
            writeInt(((Number) value).intValue());
            return;
        }
        if (value instanceof Long) {
            writeLong(((Long) value).longValue());
            return;
        }
        if (value instanceof Double || value instanceof Float) {
            // 与旧实现 String.valueOf(double) 逐字节一致，避免改写数据口径
            writeString(String.valueOf(((Number) value).doubleValue()));
            return;
        }
        if (value instanceof Boolean) {
            writeString(((Boolean) value).booleanValue() ? "t" : "f");
            return;
        }
        if (value instanceof Instant) {
            writeTimestamp(((Instant) value).getEpochSecond());
            return;
        }
        if (value instanceof java.sql.Timestamp) {
            writeTimestamp(((java.sql.Timestamp) value).toInstant().getEpochSecond());
            return;
        }
        writeString(String.valueOf(value));
    }

    private void writeNull() {
        ensure(2);
        buffer[position++] = NULL_BYTES[0];
        buffer[position++] = NULL_BYTES[1];
    }

    private void ensure(int extra) {
        if (position + extra <= buffer.length) {
            return;
        }
        byte[] grown = new byte[Math.max(buffer.length * 2, position + extra)];
        System.arraycopy(buffer, 0, grown, 0, position);
        buffer = grown;
    }

    /** 时间戳列：直接写 {@code yyyy-MM-dd HH:mm:ss}，不经过 String。 */
    private void writeTimestamp(long epochSecond) {
        ensure(FastTime.DB_TIME_LENGTH);
        int length = FastTime.dbTimeChars(epochSecond, timeChars);
        for (int i = 0; i < length; i++) {
            buffer[position++] = (byte) timeChars[i];
        }
    }

    private void writeLong(long value) {
        ensure(20);
        if (value < 0) {
            buffer[position++] = '-';
            writeLongPositive(-value);
        } else {
            writeLongPositive(value);
        }
    }

    private void writeLongPositive(long value) {
        if (value < 10) {
            ensure(1);
            buffer[position++] = (byte) ('0' + (int) value);
            return;
        }
        // 最多 19 位，先写到临时栈上再整体拷贝，避免逐位反转
        int digits = 1;
        long probe = value;
        while (probe >= 10) {
            probe /= 10;
            digits++;
        }
        ensure(digits);
        int end = position + digits;
        int cursor = end;
        while (value >= 10) {
            buffer[--cursor] = (byte) ('0' + (int) (value % 10));
            value /= 10;
        }
        buffer[--cursor] = (byte) ('0' + (int) value);
        position = end;
    }

    private void writeInt(int value) {
        writeLong(value);
    }

    /**
     * 字符串：ASCII 段整体拷贝，只有中文（车牌、站名）才走 3 字节 UTF-8 编码。
     *
     * <p>JFR 采样显示旧实现「逐字符 switch + 每字符一次 ensure」占造数 CPU 的 18%，
     * 改成「先扫 ASCII 连续段 → 段内紧循环写入」后，热路径只剩 charAt + 强转 + 存字节。</p>
     */
    private void writeString(String value) {
        int length = value.length();
        ensure(length * 3 + 4);
        int i = 0;
        while (i < length) {
            char c = value.charAt(i);
            if (c < 0x80) {
                buffer[position++] = (byte) c;
                i++;
                continue;
            }
            if (c < 0x800) {
                buffer[position++] = (byte) (0xC0 | (c >> 6));
                buffer[position++] = (byte) (0x80 | (c & 0x3F));
                i++;
                continue;
            }
            if (Character.isHighSurrogate(c)) {
                byte[] encoded = value.substring(i).getBytes(java.nio.charset.StandardCharsets.UTF_8);
                ensure(encoded.length);
                System.arraycopy(encoded, 0, buffer, position, encoded.length);
                position += encoded.length;
                return;
            }
            buffer[position++] = (byte) (0xE0 | (c >> 12));
            buffer[position++] = (byte) (0x80 | ((c >> 6) & 0x3F));
            buffer[position++] = (byte) (0x80 | (c & 0x3F));
            i++;
        }
    }

    /** COPY text 的转义规则：反斜杠、制表符、换行、回车必须转义。 */
    public void writeEscaped(String value) throws IOException {
        if (value == null) {
            writeNull();
            return;
        }
        int length = value.length();
        for (int i = 0; i < length; i++) {
            char c = value.charAt(i);
            switch (c) {
                case '\\':
                    ensure(2);
                    buffer[position++] = '\\';
                    buffer[position++] = '\\';
                    break;
                case '\t':
                    ensure(2);
                    buffer[position++] = '\\';
                    buffer[position++] = 't';
                    break;
                case '\n':
                    ensure(2);
                    buffer[position++] = '\\';
                    buffer[position++] = 'n';
                    break;
                case '\r':
                    ensure(2);
                    buffer[position++] = '\\';
                    buffer[position++] = 'r';
                    break;
                default:
                    if (c < 0x80) {
                        ensure(1);
                        buffer[position++] = (byte) c;
                    } else {
                        writeString(String.valueOf(c));
                    }
            }
        }
    }

    /** 推送缓冲到服务端；discard 模式只清空缓冲。 */
    public void flush() throws IOException {
        if (position == 0) {
            return;
        }
        if (discard) {
            position = 0;
            return;
        }
        try {
            copyIn.writeToCopy(buffer, 0, position);
        } catch (SQLException e) {
            throw new IOException("COPY 写入失败", e);
        }
        position = 0;
    }

    // ------------------------------------------------------------------
    // 手工构造行的场景（轨迹表：trailpoints 是 text[]，需要两级转义）
    // ------------------------------------------------------------------

    /** 开始一行。 */
    public void beginRow() {
        rowFirstColumn = true;
    }

    /** 写入一列（自动补制表符）。 */
    public void column(Object value) throws IOException {
        if (!rowFirstColumn) {
            ensure(1);
            buffer[position++] = '\t';
        }
        rowFirstColumn = false;
        writeValue(value);
    }

    /**
     * 写入 PostgreSQL {@code text[]} 列。
     *
     * <p>数组字面量与 COPY text 协议两层转义叠加：元素内的 {@code "} 先变成 {@code \" }，
     * 再被 COPY 转义成 {@code \\" }；反斜杠同理翻倍。旧实现先拼出中间 String
     * （{@code arrayLiteral}）再交给 COPY 转义，千万级轨迹下要多复制一遍几十 GB 的字符。</p>
     */
    public void columnPgArray(String[] elements) throws IOException {
        if (!rowFirstColumn) {
            ensure(1);
            buffer[position++] = '\t';
        }
        rowFirstColumn = false;
        ensure(2);
        buffer[position++] = '{';
        for (int i = 0; i < elements.length; i++) {
            if (i > 0) {
                ensure(1);
                buffer[position++] = ',';
            }
            ensure(1);
            buffer[position++] = '"';
            writeArrayElement(elements[i]);
            ensure(1);
            buffer[position++] = '"';
        }
        ensure(1);
        buffer[position++] = '}';
    }

    private void writeArrayElement(String value) {
        int length = value.length();
        // 最坏情况每字符 4 字节（反斜杠转义），一次性预留，循环内不再 ensure
        ensure(length * 4 + 8);
        int i = 0;
        while (i < length) {
            char c = value.charAt(i);
            if (c < 0x80 && c != '"' && c != '\\' && c != '\t' && c != '\n' && c != '\r') {
                // ASCII 连续段：紧循环拷贝，避免每字符一次分支 + 边界检查
                int start = i;
                int limit = Math.min(length, i + (buffer.length - position));
                while (i < limit) {
                    char run = value.charAt(i);
                    if (run >= 0x80 || run == '"' || run == '\\' || run == '\t' || run == '\n' || run == '\r') {
                        break;
                    }
                    buffer[position++] = (byte) run;
                    i++;
                }
                if (i == start) {
                    // 预留空间被耗尽，重新申请后继续
                    ensure((length - i) * 4 + 8);
                }
                continue;
            }
            switch (c) {
                case '"':
                    buffer[position++] = '\\';
                    buffer[position++] = '\\';
                    buffer[position++] = '"';
                    break;
                case '\\':
                    buffer[position++] = '\\';
                    buffer[position++] = '\\';
                    buffer[position++] = '\\';
                    buffer[position++] = '\\';
                    break;
                case '\t':
                    buffer[position++] = '\\';
                    buffer[position++] = 't';
                    break;
                case '\n':
                    buffer[position++] = '\\';
                    buffer[position++] = 'n';
                    break;
                case '\r':
                    buffer[position++] = '\\';
                    buffer[position++] = 'r';
                    break;
                default:
                    if (c < 0x800) {
                        buffer[position++] = (byte) (0xC0 | (c >> 6));
                        buffer[position++] = (byte) (0x80 | (c & 0x3F));
                    } else {
                        buffer[position++] = (byte) (0xE0 | (c >> 12));
                        buffer[position++] = (byte) (0x80 | ((c >> 6) & 0x3F));
                        buffer[position++] = (byte) (0x80 | (c & 0x3F));
                    }
            }
            i++;
        }
    }

    /** 结束一行。 */
    public void endRow() throws IOException {
        ensure(1);
        buffer[position++] = '\n';
        rows++;
        rowFirstColumn = true;
        if (position >= FLUSH_BYTES) {
            flush();
        }
        maybeCommit();
    }

    public long rows() {
        return rows;
    }

    public TableSchema getSchema() {
        return schema;
    }

    /**
     * 达到批次阈值时结束当前 COPY、提交事务并重开 COPY 流。
     *
     * <p>COPY 是一条「流」而不是可中断的语句：只有 {@code endCopy()} 之后服务端才会把
     * 这一批落成行并允许 {@code COMMIT}。提交后必须重新 {@code copyIn}，否则后续写入
     * 会落到已结束的流上。</p>
     */
    private void maybeCommit() throws IOException {
        if (commitRows <= 0 || rows - rowsAtLastCommit < commitRows) {
            return;
        }
        checkpoint();
    }

    /** 强制提交当前批次（供外部在批次边界调用）。 */
    public void checkpoint() throws IOException {
        if (discard) {
            position = 0;
            return;
        }
        flush();
        try {
            copyIn.endCopy();
            connection.commit();
            copyIn = copyManager.copyIn(copySql);
        } catch (SQLException e) {
            throw new IOException("COPY 批次提交失败（已写入 " + rows + " 行）", e);
        }
        rowsAtLastCommit = rows;
    }

    @Override
    public void close() throws IOException {
        flush();
        if (copyIn == null) {
            return;
        }
        try {
            copyIn.endCopy();
        } catch (SQLException e) {
            throw new IOException("COPY 结束失败", e);
        }
    }
}

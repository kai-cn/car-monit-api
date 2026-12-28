/*
 * @description 面向 COPY 的零分配行写入器，支持 text 与 binary 两种协议。
 *
 *              旧实现的链路是「payload(Map) → String[] → StringBuilder → String → byte[] → COPY」，
 *              每行至少产生 44 个 String、一次 1 MB StringBuilder 扩容拷贝和一次整块 UTF-8 编码；
 *              JFR 采样里 StringBuilder.append / StringCoding.encode 合计占 15% 以上。
 *
 *              新实现直接把字段写进 byte[]：ASCII 走逐字节快路径，中文走手写 UTF-8 编码，
 *              整数走查表除法，时间戳走 {@link FastTime} 的按天缓存。整行零对象分配。
 *
 *              binary 模式（2026-12-09 新增）进一步省掉「客户端格式化 + 服务端解析」：
 *              int2/4/8 与 float8 直接写大端定长，timestamp 写 2000 纪元微秒，
 *              numeric 按 base-10000 分组编码，text[] 写数组二进制头。
 *              PG 侧 COPY BINARY 只做 memcpy 与类型输入，不再跑 varchar_in/numeric_in/timestamp_in。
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
import java.util.List;

/**
 * COPY 写入器（text / binary）。
 *
 * <p>缓冲按 1 MB 直接推给服务端，不再拼接整块 String；一个实例对应一条 COPY 流，
 * 跨多行复用，{@link #close()} 时才结束 COPY。</p>
 */
public final class CopyRowWriter implements Closeable {

    /**
     * 块消费者：pipelined 模式下 {@link #flush()} 不再自己写 socket，而是把整块交给写入线程。
     *
     * <p>实现必须返回一个可复用的空缓冲（通常来自池）；返回 {@code null} 时本 writer 自行分配。
     * 交出所有权的 {@code block} 由消费者负责归还池，本 writer 之后不再访问它。</p>
     */
    public interface BlockSink {

        byte[] accept(byte[] block, int length) throws IOException;
    }

    /**
     * 单次推送的字节阈值。默认 1 MB；可用 {@code -Dcopy.flush.bytes=4194304} 调整。
     *
     * <p>4 核环境下 COPY 的 syscall/驱动开销随推送次数线性增长，2 MB~4 MB 能明显减少往返，
     * 但过大会让单次 {@code writeToCopy} 阻塞更久、批次边界的内存峰值更高。</p>
     */
    private static final int FLUSH_BYTES = Integer.getInteger("copy.flush.bytes", 1 << 20);

    private static final byte[] NULL_BYTES = {'\\', 'N'};

    /** 单块目标字节数（供流水线分配缓冲用）。 */
    public static int flushBytes() {
        return FLUSH_BYTES;
    }

    /** COPY BINARY 文件签名：{@code PGCOPY\n\377\r\n\0}。 */
    private static final byte[] BINARY_SIGNATURE = {
            'P', 'G', 'C', 'O', 'P', 'Y', '\n', (byte) 0xFF, '\r', '\n', '\0'};

    /** PostgreSQL text[] 的类型 OID，二进制数组头需要写元素类型。 */
    private static final int TEXT_OID = 25;

    /** 2000-01-01 00:00:00 UTC 的 Unix 秒。binary timestamp 以此刻为纪元。 */
    private static final long PG_EPOCH_SECONDS = 946684800L;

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

    /** 是否走 COPY BINARY 协议。 */
    private final boolean binary;
    /** 列下标 → 类型标签（仅 binary 模式使用）。 */
    private final byte[] tags;
    /** 列下标 → 是否数组列。 */
    private final boolean[] arrayColumns;
    /** 列下标 → numeric scale（非 numeric 为 -1）。 */
    private final int[] numericScales;

    private byte[] buffer = new byte[FLUSH_BYTES + 8192];
    private int position;
    private long rows;
    private boolean rowFirstColumn = true;
    private final char[] timeChars = new char[32];

    /** 调试：是否已 dump 过首个缓冲。 */
    private boolean dumped;

    /** numeric 编码的临时数组，实例复用，避免每字段一次分配。 */
    private final int[] numericDigits = new int[8];
    private final int[] numericIntGroups = new int[8];
    private final int[] numericAll = new int[16];

    /** binary 模式当前行已写列数；endRow 时回填行首 int16。 */
    private int rowColumns;
    /** binary 模式当前行行首 int16 的位置。 */
    private int rowLengthPosition;
    /** binary 模式当前行起始偏移，异常时回滚用。 */
    private int rowStartPosition;

    /** 非空表示块交接模式：本 writer 不持有连接，只负责编码。 */
    private BlockSink blockSink;

    /**
     * 绑定块消费者，把「编码」与「写 socket」拆到不同线程。
     *
     * <p>必须在本 writer 第一次 {@link #flush()} 之前调用。绑定后本 writer 通常由
     * {@link #CopyRowWriter(TableSchema, boolean)} 这类无连接构造器创建：COPY 头与
     * EOF 标记都由持有连接的一方写，本 writer 只产出中间的行块。</p>
     */
    public void attachBlockSink(BlockSink sink) {
        this.blockSink = sink;
    }

    /** 是否处于块交接模式。 */
    public boolean isPipelined() {
        return blockSink != null;
    }

    public CopyRowWriter(Connection connection, TableSchema schema) throws SQLException {
        this(connection, schema, false, 0L, false, false);
    }

    public CopyRowWriter(Connection connection, TableSchema schema, boolean discard) throws SQLException {
        this(connection, schema, discard, 0L, false, false);
    }

    /**
     * @param commitRows 每写入多少行提交一次事务。大数据量必须分批：
     *                   单事务写 2 亿行会让崩溃恢复重放整个事务而全部丢失（实测见
     *                   {@code docs/flink/evidence/EV-01-columnar-crash-recovery.md}），
     *                   同时长时间持有快照会阻塞 autovacuum 与分区维护。
     */
    public CopyRowWriter(Connection connection, TableSchema schema, long commitRows) throws SQLException {
        this(connection, schema, false, commitRows, false, false);
    }

    /**
     * @param binary {@code true} 使用 COPY BINARY 协议：客户端不做数值/时间格式化，
     *               服务端不做文本解析，是造数吞吐的主要优化项
     */
    public CopyRowWriter(Connection connection, TableSchema schema, long commitRows, boolean binary)
            throws SQLException {
        this(connection, schema, false, commitRows, binary, false);
    }

    /**
     * @param freeze {@code true} 使用 {@code COPY ... FREEZE}：要求表在当前事务内已 TRUNCATE，
     *               跳过 WAL 与 hint-bit，仅适用于可重跑的造数场景
     */
    public CopyRowWriter(Connection connection, TableSchema schema, long commitRows, boolean binary,
                         boolean freeze) throws SQLException {
        this(connection, schema, false, commitRows, binary, freeze);
    }

    private CopyRowWriter(Connection connection, TableSchema schema, boolean discard, long commitRows,
                          boolean binary, boolean freeze) throws SQLException {
        this.schema = schema;
        this.slots = schema.columnSlots();
        this.columnCount = slots.length;
        this.discard = discard;
        this.commitRows = discard ? 0L : Math.max(0L, commitRows);
        this.binary = binary;
        this.tags = schema.columnTags();
        List<TableSchema.Column> columns = schema.getColumns();
        this.arrayColumns = new boolean[columnCount];
        this.numericScales = new int[columnCount];
        for (int i = 0; i < columnCount; i++) {
            this.arrayColumns[i] = columns.get(i).isArray();
            this.numericScales[i] = columns.get(i).getNumericScale();
        }
        if (discard) {
            this.connection = null;
            this.copyManager = null;
            this.copySql = null;
            this.copyIn = null;
        } else {
            this.connection = connection;
            this.copyManager = new CopyManager(connection.unwrap(BaseConnection.class));
            this.copySql = schema.copySql(binary, freeze);
            this.copyIn = copyManager.copyIn(copySql);
            if (binary) {
                writeBinaryHeader();
            }
        }
    }

    /** 仅格式化、不连接数据库（dry-run 性能诊断）。 */
    public CopyRowWriter(TableSchema schema) {
        this(schema, false);
    }

    /** 仅格式化、不连接数据库；{@code binary=true} 时按二进制编码做 dry-run。 */
    public CopyRowWriter(TableSchema schema, boolean binary) {
        this.schema = schema;
        this.slots = schema.columnSlots();
        this.columnCount = slots.length;
        this.discard = true;
        this.connection = null;
        this.copyManager = null;
        this.copySql = null;
        this.copyIn = null;
        this.commitRows = 0L;
        this.binary = binary;
        this.tags = schema.columnTags();
        List<TableSchema.Column> columns = schema.getColumns();
        this.arrayColumns = new boolean[columnCount];
        this.numericScales = new int[columnCount];
        for (int i = 0; i < columnCount; i++) {
            this.arrayColumns[i] = columns.get(i).isArray();
            this.numericScales[i] = columns.get(i).getNumericScale();
        }
    }

    /** 写入一行 payload（列顺序由表结构决定，payload 按槽位取值）。 */
    public void write(Payload payload) throws IOException {
        if (binary) {
            writeBinaryPayload(payload);
            afterRow();
            return;
        }
        for (int i = 0; i < columnCount; i++) {
            if (i > 0) {
                ensure(1);
                buffer[position++] = '\t';
            }
            writeTextValue(payload.getSlot(slots[i]), tags[i]);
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
        if (binary) {
            writeBinaryValues(values);
            afterRow();
            return;
        }
        int count = Math.min(columnCount, values.length);
        for (int i = 0; i < count; i++) {
            if (i > 0) {
                ensure(1);
                buffer[position++] = '\t';
            }
            writeTextValue(values[i], tags[i]);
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

    // ------------------------------------------------------------------
    // COPY BINARY 编码
    // ------------------------------------------------------------------

    private void writeBinaryHeader() {
        ensure(BINARY_SIGNATURE.length + 8);
        System.arraycopy(BINARY_SIGNATURE, 0, buffer, position, BINARY_SIGNATURE.length);
        position += BINARY_SIGNATURE.length;
        // flags = 0（无 OID），header extension length = 0
        writeInt4(0);
        writeInt4(0);
    }

    private void writeBinaryPayload(Payload payload) throws IOException {
        int rowStart = position;
        try {
            ensure(2);
            writeInt2(columnCount);
            for (int i = 0; i < columnCount; i++) {
                writeBinaryField(payload.getSlot(slots[i]), tags[i], arrayColumns[i], numericScales[i]);
            }
        } catch (RuntimeException e) {
            // 半行绝不能进入 COPY 流：服务端会以「insufficient data left」整批失败，
            // 且错误位置指向后续列，根因被掩盖。回滚到行首后把原始异常抛给上层。
            position = rowStart;
            throw e;
        }
    }

    private void writeBinaryValues(Object[] values) throws IOException {
        int rowStart = position;
        try {
            ensure(2);
            writeInt2(columnCount);
            int count = Math.min(columnCount, values.length);
            for (int i = 0; i < count; i++) {
                writeBinaryField(values[i], tags[i], arrayColumns[i], numericScales[i]);
            }
            for (int i = count; i < columnCount; i++) {
                writeBinaryField(null, tags[i], arrayColumns[i], numericScales[i]);
            }
        } catch (RuntimeException e) {
            position = rowStart;
            throw e;
        }
    }

    /** 行尾统一处理：计数、刷缓冲、批次提交判定。 */
    private void afterRow() throws IOException {
        rows++;
        if (position >= FLUSH_BYTES) {
            flush();
        }
        maybeCommit();
    }

    /**
     * 写一个二进制字段：先占位 4 字节长度，编码后回填。
     * NULL 用长度 -1 表示（PostgreSQL binary COPY 约定）。
     */
    private void writeBinaryField(Object value, byte tag, boolean array, int scale) throws IOException {
        if (value == null) {
            ensure(4);
            writeInt4(-1);
            return;
        }
        int lengthPosition = position;
        ensure(4);
        position += 4;
        int start = position;
        if (array) {
            writeTextArray(value);
        } else {
            switch (tag) {
                case TableSchema.TAG_BIGINT:
                    writeInt8(asLong(value));
                    break;
                case TableSchema.TAG_INTEGER:
                    writeInt4((int) asLong(value));
                    break;
                case TableSchema.TAG_SMALLINT:
                    writeInt2((int) asLong(value));
                    break;
                case TableSchema.TAG_DOUBLE:
                    writeInt8(Double.doubleToRawLongBits(asDouble(value)));
                    break;
                case TableSchema.TAG_NUMERIC:
                    writeNumeric(value, scale);
                    break;
                case TableSchema.TAG_TIMESTAMP:
                    writeTimestampBinary(value);
                    break;
                case TableSchema.TAG_BOOLEAN:
                    ensure(1);
                    buffer[position++] = (byte) (asBoolean(value) ? 1 : 0);
                    break;
                case TableSchema.TAG_BYTEA: {
                    byte[] bytes = value instanceof byte[] ? (byte[]) value : parseByteaText(String.valueOf(value));
                    ensure(bytes.length);
                    System.arraycopy(bytes, 0, buffer, position, bytes.length);
                    position += bytes.length;
                    break;
                }
                case TableSchema.TAG_UUID: {
                    byte[] uuid = uuidBytes(value);
                    ensure(16);
                    System.arraycopy(uuid, 0, buffer, position, 16);
                    position += 16;
                    break;
                }
                case TableSchema.TAG_JSONB: {
                    // PostgreSQL jsonb 二进制协议：版本字节 0x01 + UTF-8 JSON 文本
                    ensure(1);
                    buffer[position++] = 1;
                    if (value instanceof byte[]) {
                        byte[] bytes = (byte[]) value;
                        ensure(bytes.length);
                        System.arraycopy(bytes, 0, buffer, position, bytes.length);
                        position += bytes.length;
                    } else {
                        writeString(value instanceof CharSequence ? value.toString() : String.valueOf(value));
                    }
                    break;
                }
                default:
                    writeString(value instanceof CharSequence ? value.toString() : String.valueOf(value));
            }
        }
        writeInt4At(lengthPosition, position - start);
    }

    /**
     * 数值列的宽容转换。
     *
     * <p>造数器有若干列在 payload 里以字符串形式存在（例如称重表的 {@code loadRate}
     * 是 {@code String.valueOf(...)}，历史原因是它同时要进 Kafka JSON）。
     * 文本协议下 PG 会把字符串解析成数字，二进制协议必须在这里做同样的解析，
     * 否则 {@code (Number) value} 直接 ClassCastException。</p>
     */
    private static long asLong(Object value) {
        if (value instanceof Number) {
            return ((Number) value).longValue();
        }
        String text = String.valueOf(value).trim();
        if (text.isEmpty()) {
            return 0L;
        }
        if (text.indexOf('.') >= 0) {
            return (long) Double.parseDouble(text);
        }
        return Long.parseLong(text);
    }

    private static double asDouble(Object value) {
        if (value instanceof Number) {
            return ((Number) value).doubleValue();
        }
        String text = String.valueOf(value).trim();
        return text.isEmpty() ? 0D : Double.parseDouble(text);
    }

    private static boolean asBoolean(Object value) {
        if (value instanceof Boolean) {
            return ((Boolean) value).booleanValue();
        }
        if (value instanceof Number) {
            return ((Number) value).intValue() != 0;
        }
        String text = String.valueOf(value).trim();
        return "1".equals(text) || "t".equalsIgnoreCase(text) || "true".equalsIgnoreCase(text);
    }

    /** 定长大端整数写入。 */
    private void writeInt2(int value) {
        ensure(2);
        buffer[position++] = (byte) (value >>> 8);
        buffer[position++] = (byte) value;
    }

    private void writeInt4(int value) {
        ensure(4);
        buffer[position++] = (byte) (value >>> 24);
        buffer[position++] = (byte) (value >>> 16);
        buffer[position++] = (byte) (value >>> 8);
        buffer[position++] = (byte) value;
    }

    private void writeInt8(long value) {
        ensure(8);
        buffer[position++] = (byte) (value >>> 56);
        buffer[position++] = (byte) (value >>> 48);
        buffer[position++] = (byte) (value >>> 40);
        buffer[position++] = (byte) (value >>> 32);
        buffer[position++] = (byte) (value >>> 24);
        buffer[position++] = (byte) (value >>> 16);
        buffer[position++] = (byte) (value >>> 8);
        buffer[position++] = (byte) value;
    }

    private void writeInt4At(int at, int value) {
        buffer[at] = (byte) (value >>> 24);
        buffer[at + 1] = (byte) (value >>> 16);
        buffer[at + 2] = (byte) (value >>> 8);
        buffer[at + 3] = (byte) value;
    }

    private void writeInt2At(int at, int value) {
        buffer[at] = (byte) (value >>> 8);
        buffer[at + 1] = (byte) value;
    }

    /**
     * numeric 二进制编码：{@code ndigits, weight, sign, dscale, digits[]}（base 10000）。
     *
     * <p>输入先换算成 10^scale 单位的整数，再拆 4 位组。这样与文本协议
     * 「String.valueOf(double) → numeric_in 四舍五入到 scale」的结果一致，
     * 且不经过 BigDecimal 的对象分配。</p>
     */
    private void writeNumeric(Object value, int scale) {
        int dscale = scale >= 0 ? scale : 0;
        long scaled;
        if (value instanceof Double || value instanceof Float) {
            scaled = Math.round(((Number) value).doubleValue() * pow10(dscale));
        } else if (value instanceof java.math.BigDecimal) {
            scaled = ((java.math.BigDecimal) value).setScale(dscale, java.math.RoundingMode.HALF_UP)
                    .unscaledValue().longValue();
        } else if (value instanceof Number) {
            scaled = Math.round(((Number) value).doubleValue() * pow10(dscale));
        } else {
            scaled = Math.round(Double.parseDouble(String.valueOf(value)) * pow10(dscale));
        }
        boolean negative = scaled < 0;
        long abs = Math.abs(scaled);
        long divisor = pow10(dscale);
        long intPart = dscale == 0 ? abs : abs / divisor;
        long fracPart = dscale == 0 ? 0L : abs % divisor;

        // 小数部分按 4 位一组：第一组取高 4 位，末组不足 4 位时左移补零
        int fracGroups = (dscale + 3) / 4;
        int[] digits = numericDigits;
        int ndigits = 0;
        for (int i = 0; i < fracGroups; i++) {
            int remain = dscale - 4 * (i + 1);
            long group;
            if (remain >= 0) {
                group = (fracPart / pow10(remain)) % 10000L;
            } else {
                group = (fracPart % pow10(dscale - 4 * i)) * pow10(-remain);
            }
            digits[ndigits++] = (int) group;
        }
        // 整数部分按 4 位一组（低位在前，稍后反转）
        int[] intGroups = numericIntGroups;
        int intCount = 0;
        long rest = intPart;
        while (rest > 0 && intCount < intGroups.length) {
            intGroups[intCount++] = (int) (rest % 10000L);
            rest /= 10000L;
        }
        int weight = intCount - 1;
        // 合并：整数高位在前 + 小数
        int[] all = numericAll;
        int cursor = 0;
        for (int i = intCount - 1; i >= 0; i--) {
            all[cursor++] = intGroups[i];
        }
        for (int i = 0; i < ndigits; i++) {
            all[cursor++] = digits[i];
        }
        int count = cursor;
        // 去前导零组
        int from = 0;
        while (from < count && all[from] == 0) {
            from++;
            weight--;
        }
        // 去尾零组
        int to = count;
        while (to > from && all[to - 1] == 0) {
            to--;
        }
        int outDigits = to - from;
        if (outDigits == 0) {
            // 零值：PG 规范写 ndigits=0 / weight=0，符号正
            weight = 0;
        }
        ensure(8 + outDigits * 2);
        writeInt2(outDigits);
        writeInt2(weight);
        writeInt2(negative && outDigits > 0 ? 0x4000 : 0);
        writeInt2(dscale);
        for (int i = from; i < to; i++) {
            writeInt2(all[i]);
        }
    }

    private static long pow10(int exponent) {
        long result = 1L;
        for (int i = 0; i < exponent; i++) {
            result *= 10L;
        }
        return result;
    }

    /** timestamp 二进制：2000-01-01 起的微秒数，按东八区墙钟（与 FastTime 文本输出一致）。 */
    private void writeTimestampBinary(Object value) {
        long epochSecond;
        int nanos = 0;
        if (value instanceof Instant) {
            epochSecond = ((Instant) value).getEpochSecond();
            nanos = ((Instant) value).getNano();
        } else if (value instanceof java.sql.Timestamp) {
            java.sql.Timestamp ts = (java.sql.Timestamp) value;
            epochSecond = ts.getTime() / 1000L;
            nanos = ts.getNanos();
        } else if (value instanceof Number) {
            epochSecond = ((Number) value).longValue();
        } else {
            // 造数器的时间字段是 FastTime 输出的 "yyyy-MM-dd HH:mm:ss" 墙钟串，
            // 这里手写解析（无对象分配），不再走 DateTimeFormatter。
            long wallSeconds = parseDbTime(String.valueOf(value));
            writeInt8((wallSeconds - PG_EPOCH_SECONDS) * 1_000_000L);
            return;
        }
        long micros = (epochSecond + FastTime.OFFSET_SECONDS - PG_EPOCH_SECONDS) * 1_000_000L + nanos / 1000;
        writeInt8(micros);
    }

    /**
     * 解析 {@code yyyy-MM-dd HH:mm:ss} 为「墙钟秒」（以 1970-01-01 00:00:00 为 0 的同构表示）。
     * 不校验格式合法性：造数器输出格式固定，异常输入在单测中覆盖。
     */
    private static long parseDbTime(String text) {
        if (text.length() < 19 || text.charAt(10) != ' ') {
            throw new IllegalArgumentException("binary timestamp 只接受 yyyy-MM-dd HH:mm:ss: " + text);
        }
        int year = digits(text, 0, 4);
        int month = digits(text, 5, 2);
        int day = digits(text, 8, 2);
        int hour = digits(text, 11, 2);
        int minute = digits(text, 14, 2);
        int second = digits(text, 17, 2);
        long days = epochDay(year, month, day);
        return days * 86400L + hour * 3600L + minute * 60L + second;
    }

    private static int digits(String text, int from, int count) {
        int value = 0;
        for (int i = 0; i < count; i++) {
            value = value * 10 + (text.charAt(from + i) - '0');
        }
        return value;
    }

    /** Howard Hinnant 的 days_from_civil：公历年月日 → 1970 纪元天数。 */
    private static long epochDay(int year, int month, int day) {
        int y = year - (month <= 2 ? 1 : 0);
        long era = (y >= 0 ? y : y - 399) / 400;
        long yoe = y - era * 400;
        long doy = (153L * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
        long doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        return era * 146097 + doe - 719468;
    }

    /**
     * text[] 二进制：{@code ndim, flags, elem_oid, dim_len, lower_bound} + 每元素 (len, bytes)。
     * 相比文本数组的「引号 + 反斜杠」两级转义，这里只写原始 UTF-8。
     */
    private void writeTextArray(Object value) {
        String[] elements;
        if (value instanceof String[]) {
            elements = (String[]) value;
        } else if (value instanceof Object[]) {
            Object[] raw = (Object[]) value;
            elements = new String[raw.length];
            for (int i = 0; i < raw.length; i++) {
                elements[i] = raw[i] == null ? null : String.valueOf(raw[i]);
            }
        } else {
            elements = new String[]{String.valueOf(value)};
        }
        ensure(20);
        writeInt4(1);
        writeInt4(0);
        writeInt4(TEXT_OID);
        writeInt4(elements.length);
        writeInt4(1);
        for (String element : elements) {
            if (element == null) {
                writeInt4(-1);
                continue;
            }
            int lengthPosition = position;
            ensure(4);
            position += 4;
            int start = position;
            writeString(element);
            writeInt4At(lengthPosition, position - start);
        }
    }

    private void writeTextValue(Object value, byte tag) throws IOException {
        if (value != null && tag == TableSchema.TAG_BYTEA) {
            if (value instanceof byte[]) {
                writeBytea((byte[]) value);
                return;
            }
            String s = value.toString().trim();
            if (s.startsWith("\\x") || s.startsWith("\\X")) {
                writeBytea(parseByteaText(s));
                return;
            }
        }
        writeValue(value);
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
        if (value instanceof byte[]) {
            writeBytea((byte[]) value);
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

    private void writeBytea(byte[] bytes) {
        // COPY TEXT 协议中反斜杠自身是转义符，bytea hex 前缀 \x 中的 '\' 必须再转义为 '\\'，
        // 否则 \x0a 会被 COPY 解析器直接吃成换行字节。
        ensure(bytes.length * 2 + 3);
        buffer[position++] = '\\';
        buffer[position++] = '\\';
        buffer[position++] = 'x';
        for (byte b : bytes) {
            int v = b & 0xFF;
            buffer[position++] = (byte) HEX_DIGITS[v >>> 4];
            buffer[position++] = (byte) HEX_DIGITS[v & 0x0F];
        }
    }

    private static final char[] HEX_DIGITS = "0123456789abcdef".toCharArray();

    /** 解析 \\xHEX 或纯 hex 文本为字节数组。 */
    private static byte[] parseByteaText(String text) {
        String hex = text.trim();
        if (hex.startsWith("\\x") || hex.startsWith("\\X")) {
            hex = hex.substring(2);
        }
        if ((hex.length() & 1) != 0) {
            throw new IllegalArgumentException("bytea 十六进制长度必须为偶数: " + hex.length());
        }
        byte[] out = new byte[hex.length() / 2];
        for (int i = 0; i < out.length; i++) {
            int hi = Character.digit(hex.charAt(i * 2), 16);
            int lo = Character.digit(hex.charAt(i * 2 + 1), 16);
            if (hi < 0 || lo < 0) {
                throw new IllegalArgumentException("bytea 含非法十六进制字符");
            }
            out[i] = (byte) ((hi << 4) | lo);
        }
        return out;
    }

    /** uuid 值转 16 字节：接受 java.util.UUID、byte[16]、带/不带连字符的 32 位 hex。 */
    private static byte[] uuidBytes(Object value) {
        if (value instanceof java.util.UUID) {
            java.util.UUID u = (java.util.UUID) value;
            byte[] out = new byte[16];
            long msb = u.getMostSignificantBits();
            long lsb = u.getLeastSignificantBits();
            for (int i = 0; i < 8; i++) {
                out[i] = (byte) (msb >>> (56 - i * 8));
                out[8 + i] = (byte) (lsb >>> (56 - i * 8));
            }
            return out;
        }
        if (value instanceof byte[] && ((byte[]) value).length == 16) {
            return (byte[]) value;
        }
        String hex = String.valueOf(value).replace("-", "").trim();
        if (hex.length() != 32) {
            throw new IllegalArgumentException("非法 uuid 值: " + value);
        }
        byte[] out = new byte[16];
        for (int i = 0; i < 16; i++) {
            int hi = Character.digit(hex.charAt(i * 2), 16);
            int lo = Character.digit(hex.charAt(i * 2 + 1), 16);
            if (hi < 0 || lo < 0) {
                throw new IllegalArgumentException("非法 uuid 值: " + value);
            }
            out[i] = (byte) ((hi << 4) | lo);
        }
        return out;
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
                // ASCII 连续段批量拷贝：每字符一次边界检查改为段内紧循环
                int start = i;
                int limit = Math.min(length, i + (buffer.length - position));
                while (i < limit) {
                    char run = value.charAt(i);
                    if (run >= 0x80) {
                        break;
                    }
                    buffer[position++] = (byte) run;
                    i++;
                }
                if (i == start) {
                    ensure((length - i) * 3 + 4);
                }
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
        if (blockSink != null) {
            byte[] next = blockSink.accept(buffer, position);
            buffer = next != null ? next : new byte[FLUSH_BYTES + 8192];
            position = 0;
            return;
        }
        if (discard) {
            String dump = System.getProperty("copy.dump");
            if (dump != null && !dumped) {
                try (java.io.FileOutputStream out = new java.io.FileOutputStream(dump)) {
                    out.write(buffer, 0, position);
                }
                dumped = true;
            }
            position = 0;
            return;
        }
        String mirror = System.getProperty("copy.dump.out");
        if (mirror != null) {
            try (java.io.FileOutputStream out = new java.io.FileOutputStream(
                    mirror + "." + schema.getTable(), true)) {
                out.write(buffer, 0, position);
            }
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
        if (binary) {
            rowColumns = 0;
            rowStartPosition = position;
            ensure(2);
            rowLengthPosition = position;
            position += 2;
        }
    }

    /** 写入一列（自动补制表符）。 */
    public void column(Object value) throws IOException {
        if (binary) {
            int index = rowColumns;
            if (index >= columnCount) {
                throw new IOException("binary 行写入列数超限: " + (index + 1) + " > " + columnCount);
            }
            try {
                writeBinaryField(value, tags[index], arrayColumns[index], numericScales[index]);
            } catch (RuntimeException e) {
                position = rowStartPosition;
                rowColumns = 0;
                throw e;
            }
            rowColumns++;
            return;
        }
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
     *
     * <p>binary 模式直接写数组二进制头，元素只做 UTF-8 编码，无转义。</p>
     */
    public void columnPgArray(String[] elements) throws IOException {
        if (binary) {
            int index = rowColumns;
            if (index >= columnCount) {
                throw new IOException("binary 行写入列数超限: " + (index + 1) + " > " + columnCount);
            }
            try {
                writeBinaryField(elements, tags[index], true, numericScales[index]);
            } catch (RuntimeException e) {
                position = rowStartPosition;
                rowColumns = 0;
                throw e;
            }
            rowColumns++;
            return;
        }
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
        if (binary) {
            if (rowColumns != columnCount) {
                throw new IOException("binary 行列数不匹配: " + rowColumns + " != " + columnCount);
            }
            writeInt2At(rowLengthPosition, rowColumns);
            rowColumns = 0;
            rowFirstColumn = true;
            afterRow();
            return;
        }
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
        if (blockSink != null) {
            // 块交接模式下 writer 不持有连接，批次边界由持有连接的一方决定：
            // FREEZE 又要求整表单事务，这里只把尾巴推给写入线程。
            flush();
            rowsAtLastCommit = rows;
            return;
        }
        if (discard) {
            position = 0;
            return;
        }
        if (binary) {
            // binary COPY 的结束标记是 int16 -1，缺了它服务端会报「unexpected EOF」
            ensure(2);
            writeInt2(-1);
        }
        flush();
        try {
            copyIn.endCopy();
            connection.commit();
            copyIn = copyManager.copyIn(copySql);
            if (binary) {
                writeBinaryHeader();
            }
        } catch (SQLException e) {
            throw new IOException("COPY 批次提交失败（已写入 " + rows + " 行）", e);
        }
        rowsAtLastCommit = rows;
    }

    @Override
    public void close() throws IOException {
        if (blockSink != null) {
            // 只把尾部数据推给写入线程：EOF 与 endCopy 由持有连接的一方负责，
            // 否则多个 producer 会往同一条 COPY 流里各写一个 EOF。
            flush();
            return;
        }
        if (binary && !discard) {
            ensure(2);
            writeInt2(-1);
        }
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

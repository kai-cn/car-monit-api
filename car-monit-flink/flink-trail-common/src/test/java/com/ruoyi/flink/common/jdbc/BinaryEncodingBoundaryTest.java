/*
 * @description COPY BINARY 编码器的边界值单测。
 *
 *              不连数据库：用 discard 模式的 writer 把一行写进内存缓冲，
 *              反射取出字节后按 PostgreSQL binary COPY 的格式逐字段解析，
 *              验证长度前缀与编码值。覆盖 NULL、空串、负数、类型极值、
 *              制表符/反斜杠/中文、numeric 的 0 与负小数、timestamp 的 1970 前。
 * @author deepseek-v4.1-flash
 * @date 2026-12-09
 */
package com.ruoyi.flink.common.jdbc;

import org.junit.jupiter.api.Test;

import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

/**
 * binary COPY 边界值测试。
 */
class BinaryEncodingBoundaryTest {

    /** 与 TableSchema.Column 的构造签名一致：name, dataType, nullable, maxLength, numericScale。 */
    private static TableSchema schema() {
        List<TableSchema.Column> columns = new ArrayList<TableSchema.Column>();
        columns.add(new TableSchema.Column("c_text", "character varying", true, 128, -1));
        columns.add(new TableSchema.Column("c_i2", "smallint", true, -1, -1));
        columns.add(new TableSchema.Column("c_i4", "integer", true, -1, -1));
        columns.add(new TableSchema.Column("c_i8", "bigint", true, -1, -1));
        columns.add(new TableSchema.Column("c_f8", "double precision", true, -1, -1));
        columns.add(new TableSchema.Column("c_num2", "numeric", true, -1, 2));
        columns.add(new TableSchema.Column("c_num6", "numeric", true, -1, 6));
        columns.add(new TableSchema.Column("c_ts", "timestamp without time zone", true, -1, -1));
        return TableSchema.of("t", "boundary", columns, null);
    }

    /** 用 discard 模式写一行，反射取缓冲字节。 */
    private static byte[] encode(Object[] values) throws Exception {
        CopyRowWriter writer = new CopyRowWriter(schema(), true);
        writer.writeValues(values);
        Field bufferField = CopyRowWriter.class.getDeclaredField("buffer");
        bufferField.setAccessible(true);
        byte[] buffer = (byte[]) bufferField.get(writer);
        Field positionField = CopyRowWriter.class.getDeclaredField("position");
        positionField.setAccessible(true);
        int position = positionField.getInt(writer);
        byte[] out = new byte[position];
        System.arraycopy(buffer, 0, out, 0, position);
        return out;
    }

    private static int int2(byte[] data, int at) {
        return (short) (((data[at] & 0xFF) << 8) | (data[at + 1] & 0xFF));
    }

    private static int int4(byte[] data, int at) {
        return ((data[at] & 0xFF) << 24) | ((data[at + 1] & 0xFF) << 16)
                | ((data[at + 2] & 0xFF) << 8) | (data[at + 3] & 0xFF);
    }

    /** 跳过第 index 个字段，返回下一个字段的起始位置。 */
    private static int fieldAt(byte[] data, int columnIndex) {
        int pos = 2;
        for (int i = 0; i < columnIndex; i++) {
            int len = int4(data, pos);
            pos += 4 + Math.max(len, 0);
        }
        return pos;
    }

    private static long int8(byte[] data, int at) {
        long value = 0;
        for (int i = 0; i < 8; i++) {
            value = (value << 8) | (data[at + i] & 0xFFL);
        }
        return value;
    }

    @Test
    void nullsAreEncodedAsMinusOneLength() throws Exception {
        byte[] data = encode(new Object[]{null, null, null, null, null, null, null, null});
        assertEquals(8, int2(data, 0), "列数");
        int pos = 2;
        for (int i = 0; i < 8; i++) {
            assertEquals(-1, int4(data, pos), "第 " + i + " 列应为 NULL");
            pos += 4;
        }
        assertEquals(data.length, pos, "不应有多余字节");
    }

    @Test
    void emptyStringIsZeroLengthNotNull() throws Exception {
        byte[] data = encode(new Object[]{"", null, null, null, null, null, null, null});
        assertEquals(0, int4(data, 2), "空串长度应为 0");
    }

    @Test
    void integersUseBigEndianFixedWidth() throws Exception {
        byte[] data = encode(new Object[]{null, (short) -32768, Integer.MIN_VALUE,
                Long.MIN_VALUE, null, null, null, null});
        int pos = fieldAt(data, 1);
        assertEquals(2, int4(data, pos), "int2 长度");
        assertEquals(-32768, int2(data, pos + 4), "int2 最小值");
        pos = fieldAt(data, 2);
        assertEquals(4, int4(data, pos), "int4 长度");
        assertEquals(Integer.MIN_VALUE, int4(data, pos + 4), "int4 最小值");
        pos = fieldAt(data, 3);
        assertEquals(8, int4(data, pos), "int8 长度");
        assertEquals(Long.MIN_VALUE, int8(data, pos + 4), "int8 最小值");
    }

    @Test
    void doubleUsesRawBits() throws Exception {
        byte[] data = encode(new Object[]{null, null, null, null, -1.5d, null, null, null});
        int pos = fieldAt(data, 4);
        assertEquals(8, int4(data, pos), "float8 长度");
        long bits = int8(data, pos + 4);
        assertEquals(-1.5d, Double.longBitsToDouble(bits), 0.0, "float8 值");
    }

    @Test
    void numericZeroHasNoDigits() throws Exception {
        byte[] data = encode(new Object[]{null, null, null, null, null, 0.0d, null, null});
        int pos = fieldAt(data, 5);
        assertEquals(8, int4(data, pos), "numeric 零值长度 = 8（仅头）");
        assertEquals(0, int2(data, pos + 4), "ndigits");
        assertEquals(0, int2(data, pos + 6), "weight");
        assertEquals(0, int2(data, pos + 8), "sign");
        assertEquals(2, int2(data, pos + 10), "dscale");
    }

    @Test
    void numericNegativeAndFraction() throws Exception {
        // -0.01 → ndigits=1, weight=-1, sign=0x4000, dscale=2, digits=[100]
        byte[] data = encode(new Object[]{null, null, null, null, null, -0.01d, null, null});
        int pos = fieldAt(data, 5);
        assertEquals(10, int4(data, pos), "numeric -0.01 长度");
        assertEquals(1, int2(data, pos + 4), "ndigits");
        assertEquals(-1, int2(data, pos + 6), "weight");
        assertEquals(0x4000, int2(data, pos + 8), "负号");
        assertEquals(2, int2(data, pos + 10), "dscale");
        assertEquals(100, int2(data, pos + 12), "digits[0]");
    }

    @Test
    void numericSixScaleMatchesDecimal() throws Exception {
        // 115.123456 → ndigits=3, weight=0, dscale=6, digits=[115,1234,5600]
        byte[] data = encode(new Object[]{null, null, null, null, null, null, 115.123456d, null});
        int pos = fieldAt(data, 6);
        assertEquals(14, int4(data, pos), "numeric(9,6) 长度");
        assertEquals(3, int2(data, pos + 4), "ndigits");
        assertEquals(0, int2(data, pos + 6), "weight");
        assertEquals(6, int2(data, pos + 10), "dscale");
        assertEquals(115, int2(data, pos + 12), "digits[0]");
        assertEquals(1234, int2(data, pos + 14), "digits[1]");
        assertEquals(5600, int2(data, pos + 16), "digits[2]");
    }

    @Test
    void timestampBeforePgEpochIsNegative() throws Exception {
        // 1969-12-31 23:59:59 东八区 → 墙钟早于 2000-01-01，微秒为负
        byte[] data = encode(new Object[]{null, null, null, null, null, null, null,
                "1969-12-31 23:59:59"});
        int pos = fieldAt(data, 7);
        assertEquals(8, int4(data, pos), "timestamp 长度");
        long micros = int8(data, pos + 4);
        long expected = ((long) (-1) * 86400L + 86399L - 946684800L) * 1_000_000L;
        assertEquals(expected, micros, "timestamp 微秒（负值）");
    }

    @Test
    void textWithSpecialCharsIsRawUtf8() throws Exception {
        byte[] data = encode(new Object[]{"a\tb\\c\n中", null, null, null, null, null, null, null});
        int len = int4(data, 2);
        assertEquals("a\tb\\c\n中".getBytes(java.nio.charset.StandardCharsets.UTF_8).length, len,
                "binary 不做转义，长度即原始 UTF-8 字节数");
        String decoded = new String(data, 6, len, java.nio.charset.StandardCharsets.UTF_8);
        assertEquals("a\tb\\c\n中", decoded);
    }

    @Test
    void rowHeaderCarriesColumnCount() throws Exception {
        byte[] data = encode(new Object[]{"x", null, null, null, null, null, null, null});
        assertEquals(8, int2(data, 0), "行首 int16 列数");
    }

    @Test
    void nullValueDoesNotLeakPreviousRow() throws Exception {
        CopyRowWriter writer = new CopyRowWriter(schema(), true);
        writer.writeValues(new Object[]{"first", 1, 1, 1L, 1.0d, 1.0d, 1.0d, "2026-12-08 12:00:00"});
        writer.writeValues(new Object[]{null, null, null, null, null, null, null, null});
        Field bufferField = CopyRowWriter.class.getDeclaredField("buffer");
        bufferField.setAccessible(true);
        byte[] buffer = (byte[]) bufferField.get(writer);
        Field positionField = CopyRowWriter.class.getDeclaredField("position");
        positionField.setAccessible(true);
        int position = positionField.getInt(writer);
        byte[] data = new byte[position];
        System.arraycopy(buffer, 0, data, 0, position);

        // 第一行长度
        int first = 2;
        for (int i = 0; i < 8; i++) {
            int len = int4(data, first);
            first += 4 + Math.max(len, 0);
        }
        assertEquals(8, int2(data, first), "第二行列数");
        int pos = first + 2;
        for (int i = 0; i < 8; i++) {
            assertEquals(-1, int4(data, pos), "第二行第 " + i + " 列必须为 NULL");
            pos += 4;
        }
        assertNull(null);
    }
}

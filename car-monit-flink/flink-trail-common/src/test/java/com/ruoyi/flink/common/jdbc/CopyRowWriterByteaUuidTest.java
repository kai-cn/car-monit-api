package com.ruoyi.flink.common.jdbc;

import org.junit.jupiter.api.Test;

import java.lang.reflect.Field;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * bytea / uuid 列在 COPY BINARY 与 COPY TEXT 两种协议下的编码正确性（opt2 trailpoints_bin / cid / uuid 列）。
 */
class CopyRowWriterByteaUuidTest {

    private static TableSchema schema() {
        return TableSchema.of("jl_data01", "demo", Arrays.asList(
                new TableSchema.Column("trailpoints_bin", "bytea", true),
                new TableSchema.Column("cid", "bytea", true),
                new TableSchema.Column("u", "uuid", true)), null);
    }

    private static byte[] encoded(CopyRowWriter writer) throws Exception {
        Field fb = CopyRowWriter.class.getDeclaredField("buffer");
        fb.setAccessible(true);
        Field fp = CopyRowWriter.class.getDeclaredField("position");
        fp.setAccessible(true);
        byte[] buf = (byte[]) fb.get(writer);
        return Arrays.copyOf(buf, (Integer) fp.get(writer));
    }

    @Test
    void binaryByteaAndUuidWritesRawBytesWithLengthPrefix() throws Exception {
        CopyRowWriter w = new CopyRowWriter(schema(), true);
        byte[] blob = new byte[]{0x02, 0x01, (byte) 0xFF};
        UUID uuid = UUID.fromString("550e8400-e29b-41d4-a716-446655440000");
        w.writeValues(new Object[]{blob, new byte[16], uuid});
        byte[] out = encoded(w);
        // binary header (19B) 已写入（构造器写 header），定位最后一条记录：int16 fieldCount=3 起始
        int idx = out.length - (2 + (4 + 3) + (4 + 16) + (4 + 16));
        assertEquals(3, ((out[idx] & 0xFF) << 8) | (out[idx + 1] & 0xFF), "field count");
        assertEquals(3, readInt(out, idx + 2), "bytea len");
        assertEquals(blob[0], out[idx + 6]);
        assertEquals(blob[2], out[idx + 8]);
        assertEquals(16, readInt(out, idx + 9), "cid bytea len");
        assertEquals(16, readInt(out, idx + 29), "uuid len");
        assertEquals((byte) 0x55, out[idx + 33]);
        assertEquals((byte) 0x00, out[idx + 33 + 15]);
    }

    private static int readInt(byte[] b, int off) {
        return ((b[off] & 0xFF) << 24) | ((b[off + 1] & 0xFF) << 16)
                | ((b[off + 2] & 0xFF) << 8) | (b[off + 3] & 0xFF);
    }

    @Test
    void textByteaEscapesBackslashForCopyProtocol() throws Exception {
        CopyRowWriter w = new CopyRowWriter(schema(), false);
        w.writeValues(new Object[]{new byte[]{0x0a, (byte) 0xff}, "\\x0102",
                "550e8400-e29b-41d4-a716-446655440000"});
        String text = new String(encoded(w), StandardCharsets.UTF_8);
        // COPY TEXT 中反斜杠必须成对出现：\\x0aff 与 \\x0102（字符串字面量含两个反斜杠）
        assertEquals("\\\\x0aff\t\\\\x0102\t550e8400-e29b-41d4-a716-446655440000\n", text);
        assertTrue(text.startsWith("\\\\x"));
    }

    @Test
    void schemaTagsByteaAndUuid() {
        assertEquals(TableSchema.TAG_BYTEA, schema().getColumns().get(0).tag());
        assertEquals(TableSchema.TAG_UUID, schema().getColumns().get(2).tag());
    }
}

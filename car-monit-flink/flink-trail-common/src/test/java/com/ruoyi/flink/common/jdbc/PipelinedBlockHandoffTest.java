/*
 * @description 块交接模式（pipelined）的单测：验证把「编码」与「写 socket」拆开之后，
 *              字节流与直连模式逐字节一致，且块边界不会吞行/多写 EOF。
 *
 *              背景：FREEZE 要求表单事务，一张表只能有一条 COPY 流，旧实现因此只能单线程，
 *              客户端编码压在一个核上（299k 行/s）。流水线模式让多个 producer 各自编码，
 *              把满 1 MB 的块交给写线程按到达顺序拼接。拼接正确性的前提是
 *              「行不跨块」+「EOF 只由写线程写一次」，本测试就盯这两点。
 * @author deepseek-v4.1-flash
 * @date 2026-12-09
 */
package com.ruoyi.flink.common.jdbc;

import org.junit.jupiter.api.Test;

import java.io.ByteArrayOutputStream;
import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * 流水线块交接测试。
 */
class PipelinedBlockHandoffTest {

    private static TableSchema schema() {
        List<TableSchema.Column> columns = new ArrayList<TableSchema.Column>();
        columns.add(new TableSchema.Column("c_text", "character varying", true, 128, -1));
        columns.add(new TableSchema.Column("c_i8", "bigint", true, -1, -1));
        columns.add(new TableSchema.Column("c_num", "numeric", true, -1, 2));
        columns.add(new TableSchema.Column("c_ts", "timestamp without time zone", true, -1, -1));
        return TableSchema.of("t", "handoff", columns, null);
    }

    /** 直连模式的参照字节：discard writer 写同样的行后直接取缓冲（flush 会丢弃数据）。 */
    private static byte[] directBytes(int rows) throws Exception {
        CopyRowWriter writer = new CopyRowWriter(schema(), true);
        for (int i = 0; i < rows; i++) {
            writer.writeValues(row(i));
        }
        return bufferOf(writer);
    }

    private static byte[] bufferOf(CopyRowWriter writer) throws Exception {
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

    private static Object[] row(int i) {
        return new Object[]{"车牌" + i, (long) i, "12.34", "2026-12-08 12:00:0" + (i % 10)};
    }

    @Test
    void 块交接后的字节流与直连模式一致() throws Exception {
        int rows = 5000;
        ByteArrayOutputStream collected = new ByteArrayOutputStream();
        List<Integer> blockSizes = new ArrayList<Integer>();
        CopyRowWriter writer = new CopyRowWriter(schema(), true);
        writer.attachBlockSink((block, length) -> {
            collected.write(block, 0, length);
            blockSizes.add(length);
            // 交回一个新缓冲，模拟池回收
            return new byte[CopyRowWriter.flushBytes() + 8192];
        });
        for (int i = 0; i < rows; i++) {
            writer.writeValues(row(i));
        }
        writer.close();
        assertArrayEquals(directBytes(rows), collected.toByteArray(), "流水线拼接结果必须与直连编码逐字节相同");
        assertTrue(blockSizes.size() >= 1);
    }

    /**
     * 跨块边界的完整性：1 MB 一块与「每行一块」拼出来的字节流必须完全相同。
     *
     * <p>这是流水线的核心不变量——多个 producer 的块按到达顺序拼接后仍是合法 COPY 流，
     * 前提就是行不跨块、块内顺序不变。</p>
     */
    @Test
    void 跨块拼接与逐行切块等价() throws Exception {
        int rows = 40000;
        ByteArrayOutputStream chunked = new ByteArrayOutputStream();
        List<Integer> blockSizes = new ArrayList<Integer>();
        CopyRowWriter writer = new CopyRowWriter(schema(), true);
        writer.attachBlockSink((block, length) -> {
            chunked.write(block, 0, length);
            blockSizes.add(length);
            return new byte[CopyRowWriter.flushBytes() + 8192];
        });
        for (int i = 0; i < rows; i++) {
            writer.writeValues(row(i));
        }
        writer.close();
        assertTrue(blockSizes.size() >= 3, "40000 行应切出多个块，实际 " + blockSizes.size());

        ByteArrayOutputStream perRow = new ByteArrayOutputStream();
        CopyRowWriter reference = new CopyRowWriter(schema(), true);
        reference.attachBlockSink((block, length) -> {
            perRow.write(block, 0, length);
            // 同步消费，直接还回同一块：每行都新分配 1 MB 会把 8 GiB cgroup 打爆
            return block;
        });
        for (int i = 0; i < rows; i++) {
            reference.writeValues(row(i));
            reference.flush();
        }
        reference.close();
        assertArrayEquals(perRow.toByteArray(), chunked.toByteArray(), "块大小不应影响拼接结果");
        assertEquals(rows, rowsIn(chunked.toByteArray()), "拼接后行数必须与写入行数一致");
    }

    @Test
    void 关闭时不写EOF标记() throws Exception {
        ByteArrayOutputStream collected = new ByteArrayOutputStream();
        CopyRowWriter writer = new CopyRowWriter(schema(), true);
        writer.attachBlockSink((block, length) -> {
            collected.write(block, 0, length);
            return null;
        });
        writer.writeValues(row(1));
        writer.close();
        byte[] bytes = collected.toByteArray();
        // EOF 是 int16 -1；若 producer 自己写了 EOF，服务端会在流中间遇到 -1 而提前结束
        boolean endsWithEof = bytes.length >= 2
                && bytes[bytes.length - 2] == (byte) 0xFF && bytes[bytes.length - 1] == (byte) 0xFF;
        assertTrue(!endsWithEof, "producer 不能写 EOF，EOF 只由持有连接的一方写");
        assertEquals(1, rowsIn(bytes), "关闭后块内应恰好 1 行");
    }

    /** 按 binary COPY 的行格式数行数，顺带验证行边界没有被块切分破坏。 */
    private static int rowsIn(byte[] bytes) {
        int at = 0;
        int rows = 0;
        while (at < bytes.length) {
            int columns = (short) (((bytes[at] & 0xFF) << 8) | (bytes[at + 1] & 0xFF));
            at += 2;
            for (int c = 0; c < columns; c++) {
                int length = ((bytes[at] & 0xFF) << 24) | ((bytes[at + 1] & 0xFF) << 16)
                        | ((bytes[at + 2] & 0xFF) << 8) | (bytes[at + 3] & 0xFF);
                at += 4 + Math.max(0, length);
            }
            rows++;
        }
        assertEquals(bytes.length, at, "行边界必须与块边界对齐");
        return rows;
    }
}

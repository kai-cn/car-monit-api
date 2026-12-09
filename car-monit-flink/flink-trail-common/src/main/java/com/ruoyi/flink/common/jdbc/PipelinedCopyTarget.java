/*
 * @description 单表 COPY 流水线：把「行编码」与「写 socket」拆到不同线程，
 *              让 COPY ... FREEZE 能多 producer 并行。
 *
 *              背景：FREEZE 要求目标表在**当前事务内**被 TRUNCATE，而 TRUNCATE 会拿
 *              AccessExclusiveLock——所以一张表只能有一个写事务、一条 COPY 流。
 *              旧实现因此把 freeze 限制成单线程，客户端编码（writeString/numeric）
 *              全压在一个核上，实测只有 299k 行/s，低于 2 线程普通 COPY 的 412k。
 *
 *              做法：写连接独占一条线程，只做 writeToCopy；N 个 producer 各自持有
 *              一个无连接的 CopyRowWriter，编满 1 MB 就把整块交给队列。行永远不会
 *              跨块切分，因此多 producer 的块按到达顺序拼接后仍是合法 COPY 流。
 * @author deepseek-v4.1-flash
 * @date 2026-12-09
 */
package com.ruoyi.flink.common.jdbc;

import org.postgresql.copy.CopyIn;
import org.postgresql.copy.CopyManager;
import org.postgresql.core.BaseConnection;

import java.io.IOException;
import java.sql.Connection;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/**
 * 一张表的并行 COPY 通道：一个写线程 + 多个 producer。
 *
 * <p>生命周期：{@link #newProducer()} → 各 producer 写行 → {@link #finish()}（写 EOF、提交）。
 * 任何一步失败都可以 {@link #abort()}：连接关闭即回滚，TRUNCATE 一并撤销。</p>
 *
 * <p>内存上限：块队列 {@code queueDepth} 个 + 池内 {@code poolSize} 个 + 每个 producer
 * 手上 1 个，块大小默认 1 MB。4 producer / 9 表约 100 MB 量级，8 GiB 堆下安全。</p>
 */
public final class PipelinedCopyTarget {

    /** COPY BINARY 文件签名：{@code PGCOPY\n\377\r\n\0}。 */
    private static final byte[] BINARY_SIGNATURE = {
            'P', 'G', 'C', 'O', 'P', 'Y', '\n', (byte) 0xFF, '\r', '\n', '\0'};

    /** 队列哨兵：写线程见到它即退出。 */
    private static final Block BLOCK_EOF = new Block(new byte[0], 0);

    /** 一块已编码的行数据。行不跨块，块内字节按到达顺序即最终流顺序。 */
    private static final class Block {

        private final byte[] data;
        private final int length;

        private Block(byte[] data, int length) {
            this.data = data;
            this.length = length;
        }
    }

    private final String table;
    private final TableSchema schema;
    private final boolean binary;
    private final Connection connection;
    private final CopyManager copyManager;
    private final CopyIn copyIn;
    private final String copySql;
    private final BlockingQueue<Block> filled;
    private final BlockingQueue<byte[]> pool;
    private final int poolSize;
    private final AtomicReference<Throwable> failure = new AtomicReference<Throwable>();
    private final Thread writerThread;
    private volatile boolean finished;

    /**
     * @param connection 本表独占的连接（调用方负责创建；本类会改 autocommit=false）
     * @param queueDepth 在途块上限，越大越能吸收磁盘抖动，内存也越高
     */
    public PipelinedCopyTarget(Connection connection, TableSchema schema, boolean binary,
                               boolean freeze, int queueDepth, int poolSize) throws SQLException {
        this.table = schema.getTable();
        this.schema = schema;
        this.binary = binary;
        this.connection = connection;
        this.copySql = schema.copySql(binary, freeze);
        this.filled = new ArrayBlockingQueue<Block>(Math.max(4, queueDepth));
        this.pool = new ArrayBlockingQueue<byte[]>(Math.max(2, poolSize));
        this.poolSize = Math.max(2, poolSize);
        connection.setAutoCommit(false);
        try (Statement st = connection.createStatement()) {
            // FREEZE 的硬前提：表在本事务内被 TRUNCATE。整个装载期间持有 AccessExclusiveLock。
            st.execute("TRUNCATE TABLE " + schema.getSchema() + "." + schema.getTable());
        }
        this.copyManager = new CopyManager(connection.unwrap(BaseConnection.class));
        this.copyIn = copyManager.copyIn(copySql);
        if (binary) {
            writeBinaryHeader();
        }
        for (int i = 0; i < this.poolSize; i++) {
            pool.offer(new byte[CopyRowWriter.flushBytes() + 8192]);
        }
        this.writerThread = new Thread(this::drain, "copy-writer-" + table);
        this.writerThread.setDaemon(true);
        this.writerThread.start();
    }

    /** 写线程：唯一接触 socket 的地方。 */
    private void drain() {
        try {
            while (true) {
                Block block = filled.take();
                if (block == BLOCK_EOF) {
                    return;
                }
                copyIn.writeToCopy(block.data, 0, block.length);
                if (block.data.length == CopyRowWriter.flushBytes() + 8192 && pool.size() < poolSize) {
                    pool.offer(block.data);
                }
            }
        } catch (Throwable e) {
            failure.compareAndSet(null, e);
        }
    }

    /**
     * 新建一个 producer 写入器。返回的 writer 不持有连接，只能写行；
     * 用完必须 {@link Producer#close()}（把尾部不足一块的数据推给写线程）。
     */
    public Producer newProducer() {
        Throwable error = failure.get();
        if (error != null) {
            throw new IllegalStateException("COPY 写线程已失败: " + table, error);
        }
        CopyRowWriter writer = new CopyRowWriter(schema, binary);
        writer.attachBlockSink(this::handOff);
        return new Producer(writer);
    }

    /** producer 侧交出整块：换回一个空缓冲，避免热路径分配。 */
    private byte[] handOff(byte[] block, int length) throws IOException {
        Throwable error = failure.get();
        if (error != null) {
            throw new IOException("COPY 写线程已失败: " + table, error);
        }
        byte[] recycled = pool.poll();
        try {
            if (!filled.offer(new Block(block, length), 30, TimeUnit.SECONDS)) {
                throw new IOException("COPY 块队列阻塞超过 30s（表 " + table + "，写线程可能已卡住）");
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IOException("等待 COPY 块队列时被中断", e);
        }
        return recycled;
    }

    /**
     * 结束装载：等写线程排空队列、写 EOF、endCopy 并提交。
     *
     * <p>调用前必须关闭所有 producer，否则尾部数据仍在 producer 的缓冲里。</p>
     */
    public void finish() throws SQLException, InterruptedException {
        if (finished) {
            return;
        }
        finished = true;
        filled.offer(BLOCK_EOF);
        writerThread.join(TimeUnit.MINUTES.toMillis(10));
        if (writerThread.isAlive()) {
            abort();
            throw new IllegalStateException("COPY 写线程未在 10 分钟内退出: " + table);
        }
        Throwable error = failure.get();
        if (error != null) {
            abort();
            throw new IllegalStateException("COPY 写线程失败: " + table, error);
        }
        if (binary) {
            // binary COPY 的结束标记是 int16 -1（大端 0xFF 0xFF），缺了它服务端报 unexpected EOF
            copyIn.writeToCopy(new byte[]{(byte) 0xFF, (byte) 0xFF}, 0, 2);
        }
        copyIn.endCopy();
        connection.commit();
        connection.close();
    }

    /** 失败路径：关连接即回滚（TRUNCATE 一并撤销），并让写线程尽快退出。 */
    public void abort() {
        finished = true;
        try {
            connection.close();
        } catch (SQLException ignored) {
            // 已经在失败路径上，关连接失败没有更多可做的
        }
        filled.offer(BLOCK_EOF);
    }

    public String getTable() {
        return table;
    }

    private void writeBinaryHeader() throws SQLException {
        byte[] header = new byte[BINARY_SIGNATURE.length + 8];
        System.arraycopy(BINARY_SIGNATURE, 0, header, 0, BINARY_SIGNATURE.length);
        // flags = 0（无 OID），header extension length = 0，其余 8 字节已是 0
        copyIn.writeToCopy(header, 0, header.length);
    }

    /** producer 句柄：包装一个无连接的 writer，关闭时只推尾部数据。 */
    public final class Producer implements AutoCloseable {

        private final CopyRowWriter writer;

        private Producer(CopyRowWriter writer) {
            this.writer = writer;
        }

        public CopyRowWriter writer() {
            return writer;
        }

        @Override
        public void close() throws IOException {
            writer.close();
        }
    }
}

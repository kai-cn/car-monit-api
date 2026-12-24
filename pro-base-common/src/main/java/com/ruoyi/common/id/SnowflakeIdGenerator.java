/*
 * @description 统一 64 位雪花 ID 生成器（Leaf-snowflake 生产化）。采用 docs/unified-platform/v1.0/
 *              18-主键与分布式ID设计.md §4.1 口径：1 位符号 | 41 位毫秒（2024-01-01T00:00:00Z）
 *              | 10 位 worker_id | 12 位序列；同毫秒单调、序列溢出逻辑时间 +1ms、时钟回拨容忍
 *              阈值（默认 5ms，可配置；超过阈值 fail-closed 抛 ClockBackwardsException）、
 *              重启 last_timestamp 防复用。与 Python/MyBatis-Plus/Flink 生成器保持同一布局。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage
 *   SnowflakeIdGenerator gen = new SnowflakeIdGenerator(workerId);
 *   long id = gen.nextId();
 *   SnowflakeIdGenerator.Decoded d = gen.decode(id);
 * @dependencies 仅 JDK 标准库（java.util.concurrent.locks / java.util.function）。
 */
package com.ruoyi.common.id;

import java.util.concurrent.locks.ReentrantLock;
import java.util.function.LongConsumer;
import java.util.function.LongSupplier;

/**
 * 线程安全、同毫秒单调的 64 位雪花 ID 生成器。
 *
 * <p>布局与 {@code car-monit-api-python/app/db/snowflake.py}、{@code lakehouse.ids.SnowflakeIdFactory}、
 * Flink {@code com.ruoyi.flink.common.id.SnowflakeIdGenerator} 完全一致：</p>
 * <pre>
 * 1 bit 符号(0) | 41 bit 毫秒时间（相对 EPOCH_MS）| 10 bit worker_id | 12 bit 序列
 * </pre>
 */
public final class SnowflakeIdGenerator {

    /** 2024-01-01T00:00:00Z；41 位毫秒可用约 69 年（到 2093 年）。 */
    public static final long EPOCH_MS = 1_704_067_200_000L;
    public static final int WORKER_ID_BITS = 10;
    public static final int SEQUENCE_BITS = 12;
    public static final int MAX_WORKER_ID = (1 << WORKER_ID_BITS) - 1;
    public static final int MAX_SEQUENCE = (1 << SEQUENCE_BITS) - 1;
    public static final int WORKER_ID_SHIFT = SEQUENCE_BITS;
    public static final int TIMESTAMP_SHIFT = WORKER_ID_BITS + SEQUENCE_BITS;
    public static final long MAX_TIME_DELTA = (1L << 41) - 1;
    /** 时钟回拨容忍阈值默认值（毫秒）。 */
    public static final int DEFAULT_MAX_BACKWARDS_MS = 5;

    /** 时钟回拨超过容忍阈值（运行期/启动期），拒绝发号以避免重复或乱序 ID。 */
    public static final class ClockBackwardsException extends IllegalStateException {
        private static final long serialVersionUID = 1L;

        public ClockBackwardsException(String message) {
            super(message);
        }
    }

    /** 雪花 ID 解码结果。 */
    public static final class Decoded {
        private final long timestampMs;
        private final int workerId;
        private final int sequence;

        public Decoded(long timestampMs, int workerId, int sequence) {
            this.timestampMs = timestampMs;
            this.workerId = workerId;
            this.sequence = sequence;
        }

        public long timestampMs() {
            return timestampMs;
        }

        public int workerId() {
            return workerId;
        }

        public int sequence() {
            return sequence;
        }

        @Override
        public String toString() {
            return "Decoded{timestampMs=" + timestampMs + ", workerId=" + workerId
                    + ", sequence=" + sequence + '}';
        }
    }

    private final int workerId;
    private final long epochMs;
    private final int maxBackwardsMs;
    private final LongSupplier clock;
    private final LongConsumer onGenerate;
    private final ReentrantLock lock = new ReentrantLock();

    private long lastMs;
    private int sequence;
    private long generatedTotal;
    private long clockBackwardsTotal;
    private long clockBackwardsRejectedTotal;

    public SnowflakeIdGenerator(int workerId) {
        this(workerId, EPOCH_MS, DEFAULT_MAX_BACKWARDS_MS, System::currentTimeMillis, 0L, null);
    }

    public SnowflakeIdGenerator(int workerId, long lastTimestampMs) {
        this(workerId, EPOCH_MS, DEFAULT_MAX_BACKWARDS_MS, System::currentTimeMillis, lastTimestampMs, null);
    }

    /**
     * @param workerId          0..1023，由部署配置/租约分配，禁止硬编码
     * @param epochMs           起始纪元（毫秒），默认 2024-01-01T00:00:00Z
     * @param maxBackwardsMs    时钟回拨容忍阈值（毫秒），>= 0
     * @param clock             时钟源（测试可注入）
     * @param lastTimestampMs   上次持久化的逻辑时间戳（重启防复用）
     * @param onGenerate        每次发号后的回调（用于节流持久化 last_timestamp）
     */
    public SnowflakeIdGenerator(int workerId,
                                long epochMs,
                                int maxBackwardsMs,
                                LongSupplier clock,
                                long lastTimestampMs,
                                LongConsumer onGenerate) {
        if (workerId < 0 || workerId > MAX_WORKER_ID) {
            throw new IllegalArgumentException("worker_id 必须在 0.." + MAX_WORKER_ID + " 之间，实际 " + workerId);
        }
        if (epochMs < 0) {
            throw new IllegalArgumentException("epochMs 不能为负");
        }
        if (maxBackwardsMs < 0) {
            throw new IllegalArgumentException("maxBackwardsMs 不能为负");
        }
        if (clock == null) {
            throw new IllegalArgumentException("clock 不能为空");
        }
        if (lastTimestampMs < 0) {
            throw new IllegalArgumentException("lastTimestampMs 不能为负");
        }
        this.workerId = workerId;
        this.epochMs = epochMs;
        this.maxBackwardsMs = maxBackwardsMs;
        this.clock = clock;
        this.onGenerate = onGenerate;
        this.lastMs = lastTimestampMs;
        // 有历史时间戳时序列置最大值：重启后同毫秒/回拨窗口内首个 ID 推进到下一毫秒，避免复用
        this.sequence = lastTimestampMs > 0 ? MAX_SEQUENCE : 0;
    }

    /**
     * 生成下一个 64 位雪花 ID。
     *
     * @return 63 位正整数
     * @throws ClockBackwardsException 时钟回拨超过容忍阈值
     * @throws IllegalArgumentException 时钟早于 epoch 或超出 41 位范围
     */
    public long nextId() {
        long persistedMs;
        long value;
        lock.lock();
        try {
            long now = clock.getAsLong();
            long timestamp;
            if (now < lastMs) {
                long diff = lastMs - now;
                clockBackwardsTotal++;
                if (diff > maxBackwardsMs) {
                    clockBackwardsRejectedTotal++;
                    throw new ClockBackwardsException(
                            "时钟回拨 " + diff + " ms 超过容忍阈值 " + maxBackwardsMs
                                    + " ms（worker_id=" + workerId + "）；拒绝发号以避免重复/乱序 ID");
                }
                // 容忍窗口内：不倒退，沿用上次逻辑时间并自增序列（18 号文档 §4.1）
                timestamp = lastMs;
            } else {
                timestamp = now;
            }
            if (timestamp == lastMs) {
                sequence++;
                if (sequence > MAX_SEQUENCE) {
                    // 同毫秒 4096 个用尽（或重启/回拨推进）：逻辑时间 +1ms
                    lastMs++;
                    timestamp = lastMs;
                    sequence = 0;
                }
            } else {
                lastMs = timestamp;
                sequence = 0;
            }
            long elapsed = timestamp - epochMs;
            if (elapsed < 0) {
                throw new IllegalArgumentException(
                        "当前时间早于 epoch（" + epochMs + " ms）：无法生成 41 位时间戳");
            }
            if (elapsed > MAX_TIME_DELTA) {
                throw new IllegalArgumentException("时间戳超出 41 位范围（2093 年），无法生成雪花 ID");
            }
            value = (elapsed << TIMESTAMP_SHIFT)
                    | ((long) workerId << WORKER_ID_SHIFT)
                    | sequence;
            generatedTotal++;
            persistedMs = timestamp;
        } finally {
            lock.unlock();
        }
        if (onGenerate != null) {
            try {
                onGenerate.accept(persistedMs);
            } catch (RuntimeException ignored) {
                // 持久化失败不阻断发号；租约实现内部已记录 WARN 日志。
            }
        }
        return value;
    }

    /** 解析雪花 ID，返回时间戳/workerId/序列。 */
    public Decoded decode(long value) {
        if (value < 0) {
            throw new IllegalArgumentException("雪花 ID 必须是 63 位正整数");
        }
        int seq = (int) (value & MAX_SEQUENCE);
        int worker = (int) ((value >> WORKER_ID_SHIFT) & MAX_WORKER_ID);
        long elapsed = value >>> TIMESTAMP_SHIFT;
        return new Decoded(elapsed + epochMs, worker, seq);
    }

    public int getWorkerId() {
        return workerId;
    }

    public long getEpochMs() {
        return epochMs;
    }

    public int getMaxBackwardsMs() {
        return maxBackwardsMs;
    }

    public long getLastTimestampMs() {
        lock.lock();
        try {
            return lastMs;
        } finally {
            lock.unlock();
        }
    }

    public long getGeneratedTotal() {
        lock.lock();
        try {
            return generatedTotal;
        } finally {
            lock.unlock();
        }
    }

    public long getClockBackwardsTotal() {
        lock.lock();
        try {
            return clockBackwardsTotal;
        } finally {
            lock.unlock();
        }
    }

    public long getClockBackwardsRejectedTotal() {
        lock.lock();
        try {
            return clockBackwardsRejectedTotal;
        } finally {
            lock.unlock();
        }
    }
}

/*
 * @description 统一 64 位雪花 ID 生成器（Flink 侧）：采用 docs/unified-platform/v1.0/
 *              18-主键与分布式ID设计.md §4.1 口径——1 位符号 | 41 位毫秒（2024-01-01T00:00:00Z）
 *              | 10 位 worker_id | 12 位序列；与 Java API / Python API / lakehouse 生成器布局和
 *              回拨语义完全一致（同毫秒单调、溢出逻辑时间 +1ms、回拨容忍默认 5ms、超阈值 fail-closed）。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage
 *   作业算子内：SnowflakeIdGenerator gen = SnowflakeIdGenerator.fromConfig(getRuntimeContext().getIndexOfThisSubtask());
 *   单机工具/模拟器：SnowflakeIdGenerator gen = SnowflakeIdGenerator.fromConfig();
 *   显式指定：环境变量 CAR_MONIT_SNOWFLAKE_WORKER_ID=0..1023（或 -Dsnowflake.worker.id=...）。
 * @dependencies 仅 JDK 标准库（java.util.concurrent.locks / java.util.function）。
 */
package com.ruoyi.flink.common.id;

import java.net.InetAddress;
import java.util.concurrent.locks.ReentrantLock;
import java.util.function.LongSupplier;

/**
 * 线程安全、同毫秒单调的 64 位雪花 ID 生成器（Flink 侧统一实现）。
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
    public static final int DEFAULT_MAX_BACKWARDS_MS = 5;

    /** 统一口径的 worker_id 环境变量/系统属性名（与 Java API 一致）。 */
    public static final String WORKER_ID_ENV = "CAR_MONIT_SNOWFLAKE_WORKER_ID";
    public static final String WORKER_ID_PROPERTY = "snowflake.worker.id";
    public static final String MAX_BACKWARDS_ENV = "CAR_MONIT_SNOWFLAKE_MAX_BACKWARDS_MS";

    /** 时钟回拨超过容忍阈值（运行期），拒绝发号以避免重复/乱序 ID。 */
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
    }

    private final int workerId;
    private final long epochMs;
    private final int maxBackwardsMs;
    private final LongSupplier clock;
    private final ReentrantLock lock = new ReentrantLock();

    private long lastMs;
    private int sequence;
    private long generatedTotal;
    private long clockBackwardsTotal;
    private long clockBackwardsRejectedTotal;

    public SnowflakeIdGenerator(int workerId) {
        this(workerId, EPOCH_MS, DEFAULT_MAX_BACKWARDS_MS, System::currentTimeMillis, 0L);
    }

    public SnowflakeIdGenerator(int workerId, long lastTimestampMs) {
        this(workerId, EPOCH_MS, DEFAULT_MAX_BACKWARDS_MS, System::currentTimeMillis, lastTimestampMs);
    }

    public SnowflakeIdGenerator(int workerId,
                                long epochMs,
                                int maxBackwardsMs,
                                LongSupplier clock,
                                long lastTimestampMs) {
        if (workerId < 0 || workerId > MAX_WORKER_ID) {
            throw new IllegalArgumentException(
                    "worker_id 必须在 0.." + MAX_WORKER_ID + " 之间，实际 " + workerId);
        }
        if (epochMs < 0) {
            throw new IllegalArgumentException("epochMs 不能为负");
        }
        if (maxBackwardsMs < 0) {
            throw new IllegalArgumentException("maxBackwardsMs 不能为负");
        }
        if (lastTimestampMs < 0) {
            throw new IllegalArgumentException("lastTimestampMs 不能为负");
        }
        this.workerId = workerId;
        this.epochMs = epochMs;
        this.maxBackwardsMs = maxBackwardsMs;
        this.clock = clock == null ? System::currentTimeMillis : clock;
        this.lastMs = lastTimestampMs;
        // 有历史时间戳时序列置最大值：重启后同毫秒/回拨窗口内首个 ID 推进到下一毫秒，避免复用
        this.sequence = lastTimestampMs > 0 ? MAX_SEQUENCE : 0;
    }

    /**
     * 按环境变量/系统属性构造默认 worker_id 的生成器（模拟器/单机工具用）。
     * 显式配置优先；未配置时按 主机名+进程号 派生（避免多 JVM 共用 worker_id=0）。
     */
    public static SnowflakeIdGenerator fromConfig() {
        return fromConfig(0);
    }

    /**
     * 按 Flink subtask 序号派生唯一 worker_id（同一 TaskManager 内并行子任务不碰撞）。
     *
     * @param subtaskIndex 当前算子并行子任务下标（从 0 开始）
     */
    public static SnowflakeIdGenerator fromConfig(int subtaskIndex) {
        int base = resolveBaseWorkerId();
        int workerId = Math.floorMod(base + subtaskIndex, MAX_WORKER_ID + 1);
        int maxBackwards = DEFAULT_MAX_BACKWARDS_MS;
        String raw = System.getenv(MAX_BACKWARDS_ENV);
        if (raw == null || raw.trim().isEmpty()) {
            raw = System.getProperty(MAX_BACKWARDS_ENV);
        }
        if (raw != null && !raw.trim().isEmpty()) {
            try {
                maxBackwards = Integer.parseInt(raw.trim());
            } catch (NumberFormatException ignored) {
                maxBackwards = DEFAULT_MAX_BACKWARDS_MS;
            }
        }
        if (maxBackwards < 0) {
            maxBackwards = DEFAULT_MAX_BACKWARDS_MS;
        }
        return new SnowflakeIdGenerator(workerId, EPOCH_MS, maxBackwards, System::currentTimeMillis, 0L);
    }

    private static int resolveBaseWorkerId() {
        String raw = System.getenv(WORKER_ID_ENV);
        if (raw == null || raw.trim().isEmpty()) {
            raw = System.getProperty(WORKER_ID_PROPERTY);
        }
        if (raw != null && !raw.trim().isEmpty()) {
            try {
                int value = Integer.parseInt(raw.trim());
                if (value < 0 || value > MAX_WORKER_ID) {
                    throw new IllegalArgumentException(
                            WORKER_ID_ENV + "=" + raw + " 必须在 0.." + MAX_WORKER_ID + " 之间");
                }
                return value;
            } catch (NumberFormatException e) {
                throw new IllegalArgumentException(
                        WORKER_ID_ENV + "=" + raw + " 不是 0.." + MAX_WORKER_ID + " 的整数", e);
            }
        }
        // 未显式配置：按主机名 + JVM 进程号派生一个稳定值（同机多进程/多 Flink subtask 可区分）
        String host;
        try {
            host = InetAddress.getLocalHost().getHostName();
        } catch (Exception e) {
            host = "localhost";
        }
        long pid = ProcessHandle.current().pid();
        return Math.floorMod(host.hashCode() * 31 + (int) (pid % 1024), MAX_WORKER_ID + 1);
    }

    /**
     * 生成下一个 64 位雪花 ID。
     *
     * @throws ClockBackwardsException 时钟回拨超过容忍阈值
     * @throws IllegalArgumentException 时钟早于 epoch 或超出 41 位范围
     */
    public long nextId() {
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
                timestamp = lastMs;
            } else {
                timestamp = now;
            }
            if (timestamp == lastMs) {
                sequence++;
                if (sequence > MAX_SEQUENCE) {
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
            generatedTotal++;
            return (elapsed << TIMESTAMP_SHIFT)
                    | ((long) workerId << WORKER_ID_SHIFT)
                    | sequence;
        } finally {
            lock.unlock();
        }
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

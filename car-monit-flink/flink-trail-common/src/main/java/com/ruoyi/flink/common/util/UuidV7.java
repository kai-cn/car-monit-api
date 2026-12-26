/*
 * @description RFC 9562 UUIDv7 生成器：48 位毫秒时间戳 + 12 位毫秒内单调序列 + 62 位随机，
 *              时间有序、无锁、无 SecureRandom 开销，可替代 UUIDv4 用于全部 uuid 列
 *              （datauuid / guid / event_id），并显著改善 uuid 唯一索引的插入局部性。
 * @date 2026-12-26
 */
package com.ruoyi.flink.common.util;

import java.util.UUID;
import java.util.concurrent.ThreadLocalRandom;

/**
 * UUIDv7（RFC 9562 §5.7）生成与校验工具。
 *
 * <p>布局（大端 128 bit）：
 * <pre>
 *  unix_ts_ms (48) | ver=0111 (4) | rand_a / seq (12) | variant=10 (2) | rand_b (62)
 * </pre>
 * 每个线程持有独立状态，避免 AtomicLong/Synchronized 成为亿级造数瓶颈；
 * 同线程内时间戳单调不回退，同一毫秒内 rand_a 递增（超过 4095 时推进 1ms），
 * 跨线程通过独立的 62 位随机数避免碰撞。
 */
public final class UuidV7 {

    private static final long PROCESS_SALT = ThreadLocalRandom.current().nextLong();

    private static final ThreadLocal<State> STATE = new ThreadLocal<State>() {
        @Override
        protected State initialValue() {
            return new State();
        }
    };

    private UuidV7() {
    }

    private static final class State {
        /** 上一次使用的毫秒时间戳（保证单调）。 */
        long lastMs = Long.MIN_VALUE;
        /** 毫秒内 12 位计数器。 */
        int seq;
        /** 每线程独立的随机源。 */
        final java.util.SplittableRandom rand =
                new java.util.SplittableRandom(PROCESS_SALT ^ Thread.currentThread().hashCode() ^ System.nanoTime());
    }

    /** 使用当前系统时钟生成 UUIDv7。 */
    public static UUID next() {
        return next(System.currentTimeMillis());
    }

    /** 使用当前系统时钟生成 36 字符标准形态的 UUIDv7 字符串。 */
    public static String nextString() {
        return next().toString();
    }

    /**
     * 以指定事件时间（epoch millis）生成 UUIDv7，并把该时间嵌入高 48 位。
     * 历史数据回灌时推荐传入事件时间，使 UUID 与业务时间同序，且分区/索引局部性更好。
     * 若同一线程内传入的时间早于上一次调用，则取上一次时间以保证单调。
     */
    public static UUID next(long epochMillis) {
        State s = STATE.get();
        long ms = Math.max(epochMillis, s.lastMs);
        int seq;
        if (ms == s.lastMs) {
            seq = s.seq + 1;
            if (seq > 0xFFF) {
                ms = s.lastMs + 1;
                seq = s.rand.nextInt(1 << 12);
            }
        } else {
            seq = s.rand.nextInt(1 << 12);
        }
        s.lastMs = ms;
        s.seq = seq;
        long msb = ((ms & 0xFFFF_FFFF_FFFFL) << 16) | 0x7000L | (seq & 0xFFFL);
        long lsb = 0x8000_0000_0000_0000L | (s.rand.nextLong() & 0x3FFF_FFFF_FFFF_FFFFL);
        return new UUID(msb, lsb);
    }

    /** 以指定事件时间生成 36 字符标准形态的 UUIDv7 字符串。 */
    public static String stringForTimestamp(long epochMillis) {
        return next(epochMillis).toString();
    }

    /**
     * 确定性 UUIDv7：高 48 位仍为事件毫秒时间、版本仍为 7、变体仍为 RFC 4122，
     * 但 rand_a/rand_b 由 seed 快速哈希得到。适用于需要「同幂等键 + 同事件时间 → 同 UUID」
     * 的 CDC / Outbox / 归档写入（ON CONFLICT (event_id) DO NOTHING 依赖此幂等性）。
     */
    public static UUID fromSeed(long epochMillis, String seed) {
        String key = seed == null ? "" : seed;
        long h1 = 0xcbf2_9ce4_8422_2325L;
        long h2 = 0x9e37_79b9_7f4a_7c15L ^ epochMillis;
        for (int i = 0; i < key.length(); i++) {
            int c = key.charAt(i);
            h1 = (h1 ^ c) * 0x0100_0000_01b3L;
            h2 = (h2 + c) * 0x9e37_79b9_7f4a_7c15L;
            h2 ^= h2 >>> 29;
        }
        h1 ^= h1 >>> 33;
        h1 *= 0xff51_afd7_ed55_8ccdL;
        h1 ^= h1 >>> 33;
        h2 *= 0xc4ce_b9fe_1a85_ec53L;
        h2 ^= h2 >>> 31;
        long msb = ((epochMillis & 0xFFFF_FFFF_FFFFL) << 16) | 0x7000L | (h1 & 0xFFFL);
        long lsb = 0x8000_0000_0000_0000L | (h2 & 0x3FFF_FFFF_FFFF_FFFFL);
        return new UUID(msb, lsb);
    }

    public static boolean isV7(UUID u) {
        return u != null && u.version() == 7 && u.variant() == 2;
    }

    public static boolean isV7(String s) {
        if (s == null) {
            return false;
        }
        try {
            return isV7(UUID.fromString(s));
        } catch (IllegalArgumentException e) {
            return false;
        }
    }

    /** 提取 UUIDv7 高 48 位嵌入的毫秒时间戳。 */
    public static long timestampMillis(UUID u) {
        if (!isV7(u)) {
            throw new IllegalArgumentException("不是 UUIDv7: " + u);
        }
        return u.getMostSignificantBits() >>> 16;
    }
}

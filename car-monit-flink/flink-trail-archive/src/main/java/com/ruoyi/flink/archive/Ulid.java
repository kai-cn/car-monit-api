package com.ruoyi.flink.archive;

import java.security.SecureRandom;
import java.util.concurrent.locks.ReentrantLock;

/**
 * ULID 生成器：48 位毫秒时间戳 + 80 位随机数，Crockford Base32，26 字符定长。
 *
 * <p>与 {@code car-monit-lakehouse/src/lakehouse/ids.py} 语义一致：
 * 同毫秒内随机部分自增（monotonic），保证 {@code ingest_id} 字典序近似写入顺序；
 * 时钟回拨时不倒退时间戳，只自增随机部分。
 *
 * <p>为什么不用 {@code UUID.randomUUID()}：UUIDv4 无序，Iceberg 里按主键排序会打散；
 * ULID 前缀单调，便于排查"哪一批先落"。
 *
 * @author A-流
 * @since T-05
 */
public final class Ulid {

    private static final char[] ALPHABET =
            "0123456789ABCDEFGHJKMNPQRSTVWXYZ".toCharArray();

    private static final int TIME_CHARS = 10;

    private static final int RANDOM_CHARS = 16;

    private static final int RANDOM_BYTES = 10;

    private final SecureRandom random;

    private final ReentrantLock lock = new ReentrantLock();

    private long lastTimeMs = -1L;

    private final byte[] lastRandom = new byte[RANDOM_BYTES];

    public Ulid() {
        this(new SecureRandom());
    }

    public Ulid(SecureRandom random) {
        this.random = random;
    }

    /**
     * 生成下一个 ULID。
     *
     * @return 26 字符 Crockford Base32
     */
    public String next() {
        return next(System.currentTimeMillis());
    }

    /**
     * 用指定毫秒时间生成（测试用，便于固定时钟）。
     *
     * @param nowMs 毫秒时间戳
     * @return 26 字符 ULID
     */
    public String next(long nowMs) {
        lock.lock();
        try {
            if (nowMs > lastTimeMs) {
                random.nextBytes(lastRandom);
                lastTimeMs = nowMs;
            } else {
                increment(lastRandom);
                if (isZero(lastRandom)) {
                    // 80 位随机空间在同一毫秒内耗尽（实际不可能），推进 1ms 兜底
                    lastTimeMs += 1;
                }
            }
            return encodeTime(lastTimeMs) + encodeRandom(lastRandom);
        } finally {
            lock.unlock();
        }
    }

    private static String encodeTime(long value) {
        char[] out = new char[TIME_CHARS];
        for (int i = TIME_CHARS - 1; i >= 0; i--) {
            out[i] = ALPHABET[(int) (value & 0x1F)];
            value >>>= 5;
        }
        return new String(out);
    }

    private static String encodeRandom(byte[] bytes) {
        char[] out = new char[RANDOM_CHARS];
        for (int i = 0; i < RANDOM_CHARS; i++) {
            int value = 0;
            for (int bit = 0; bit < 5; bit++) {
                int index = i * 5 + bit;
                int byteIndex = index >>> 3;
                int bitIndex = 7 - (index & 7);
                value = (value << 1) | ((bytes[byteIndex] >>> bitIndex) & 1);
            }
            out[i] = ALPHABET[value];
        }
        return new String(out);
    }

    private static void increment(byte[] bytes) {
        for (int i = bytes.length - 1; i >= 0; i--) {
            if (++bytes[i] != 0) {
                return;
            }
        }
    }

    private static boolean isZero(byte[] bytes) {
        for (byte b : bytes) {
            if (b != 0) {
                return false;
            }
        }
        return true;
    }

    /**
     * 解析 ULID 的毫秒时间戳（对账/排查用）。
     *
     * @param ulid 26 字符
     * @return 毫秒时间戳
     */
    public static long timestampMs(String ulid) {
        if (ulid == null || ulid.length() != 26) {
            throw new IllegalArgumentException("ULID 长度必须是 26");
        }
        long value = 0L;
        for (int i = 0; i < TIME_CHARS; i++) {
            value = (value << 5) | decode(ulid.charAt(i));
        }
        return value;
    }

    private static int decode(char ch) {
        int index = new String(ALPHABET).indexOf(Character.toUpperCase(ch));
        if (index < 0) {
            throw new IllegalArgumentException("非法 ULID 字符: " + ch);
        }
        return index;
    }
}

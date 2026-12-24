/*
 * @description 统一雪花生成器（Java 侧）单测：布局/解码、同毫秒单调、序列溢出、时钟回拨容忍与拒绝、
 *              重启防复用、并发唯一。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage mvn -pl pro-base-common test -Dtest=SnowflakeIdGeneratorTest（需 JDK 21）
 * @dependencies JUnit 5 / AssertJ（spring-boot-starter-test）。
 */
package com.ruoyi.common.id;

import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class SnowflakeIdGeneratorTest {

    private static final long T0 = 1_800_000_000_000L;

    @Test
    void layoutAndDecodeRoundtrip() {
        assertThat(SnowflakeIdGenerator.EPOCH_MS).isEqualTo(1_704_067_200_000L);
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                1023, SnowflakeIdGenerator.EPOCH_MS, 5, () -> T0, 0L, null);
        long value = generator.nextId();
        long expected = ((T0 - SnowflakeIdGenerator.EPOCH_MS) << 22) | (1023L << 12);
        assertThat(value).isEqualTo(expected);
        assertThat(value).isPositive();

        SnowflakeIdGenerator.Decoded decoded = generator.decode(value);
        assertThat(decoded.timestampMs()).isEqualTo(T0);
        assertThat(decoded.workerId()).isEqualTo(1023);
        assertThat(decoded.sequence()).isZero();
    }

    @Test
    void invalidArgumentsRejected() {
        assertThatThrownBy(() -> new SnowflakeIdGenerator(-1)).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> new SnowflakeIdGenerator(1024)).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> new SnowflakeIdGenerator(
                1, -1, 5, System::currentTimeMillis, 0L, null)).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> new SnowflakeIdGenerator(
                1, SnowflakeIdGenerator.EPOCH_MS, -1, System::currentTimeMillis, 0L, null))
                .isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void timestampBeforeEpochRejected() {
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                1, SnowflakeIdGenerator.EPOCH_MS, 5, () -> 1_000L, 0L, null);
        assertThatThrownBy(generator::nextId).isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void monotonicAndUniqueWithinSameMillisecond() {
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                7, SnowflakeIdGenerator.EPOCH_MS, 5, () -> T0, 0L, null);
        long previous = -1L;
        Set<Long> seen = new HashSet<>();
        for (int i = 0; i < 5000; i++) {
            long value = generator.nextId();
            assertThat(value).isGreaterThan(previous);
            assertThat(seen.add(value)).isTrue();
            previous = value;
        }
    }

    @Test
    void sequenceOverflowAdvancesLogicalMillisecond() {
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                1, SnowflakeIdGenerator.EPOCH_MS, 5, () -> T0, 0L, null);
        long last = 0L;
        for (int i = 0; i < 4097; i++) {
            last = generator.nextId();
        }
        SnowflakeIdGenerator.Decoded decoded = generator.decode(last);
        assertThat(decoded.timestampMs()).isEqualTo(T0 + 1);
        assertThat(decoded.sequence()).isZero();
    }

    @Test
    void clockBackwardsWithinToleranceKeepsMonotonic() {
        AtomicLong clock = new AtomicLong(T0);
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                1, SnowflakeIdGenerator.EPOCH_MS, 5, clock::get, 0L, null);
        long first = generator.nextId();
        clock.set(T0 - 3);
        long second = generator.nextId();
        assertThat(second).isGreaterThan(first);
        assertThat(generator.getClockBackwardsTotal()).isEqualTo(1L);
        assertThat(generator.getClockBackwardsRejectedTotal()).isZero();
        SnowflakeIdGenerator.Decoded decoded = generator.decode(second);
        assertThat(decoded.timestampMs()).isEqualTo(T0);
        assertThat(decoded.sequence()).isEqualTo(1);
    }

    @Test
    void clockBackwardsBeyondToleranceRaises() {
        AtomicLong clock = new AtomicLong(T0);
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                1, SnowflakeIdGenerator.EPOCH_MS, 5, clock::get, 0L, null);
        long first = generator.nextId();
        clock.set(T0 - 50);
        assertThatThrownBy(generator::nextId)
                .isInstanceOf(SnowflakeIdGenerator.ClockBackwardsException.class);
        assertThat(generator.getClockBackwardsRejectedTotal()).isEqualTo(1L);
        clock.set(T0 + 10);
        assertThat(generator.nextId()).isGreaterThan(first);
    }

    @Test
    void restartLastTimestampNeverReusesSameMillisecond() {
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                2, SnowflakeIdGenerator.EPOCH_MS, 5, () -> T0, T0, null);
        SnowflakeIdGenerator.Decoded decoded = generator.decode(generator.nextId());
        assertThat(decoded.timestampMs()).isEqualTo(T0 + 1);
        assertThat(decoded.workerId()).isEqualTo(2);
        assertThat(decoded.sequence()).isZero();

        SnowflakeIdGenerator later = new SnowflakeIdGenerator(
                2, SnowflakeIdGenerator.EPOCH_MS, 5, () -> T0 + 100, T0, null);
        SnowflakeIdGenerator.Decoded d2 = later.decode(later.nextId());
        assertThat(d2.timestampMs()).isEqualTo(T0 + 100);
        assertThat(d2.sequence()).isZero();
    }

    @Test
    void concurrentThreadsAreUnique() throws Exception {
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                3, SnowflakeIdGenerator.EPOCH_MS, 5, () -> T0, 0L, null);
        int threads = 4;
        int perThread = 1000;
        ExecutorService pool = Executors.newFixedThreadPool(threads);
        List<Long> out = Collections.synchronizedList(new ArrayList<>());
        CountDownLatch ready = new CountDownLatch(threads);
        CountDownLatch go = new CountDownLatch(1);
        for (int t = 0; t < threads; t++) {
            pool.submit(() -> {
                ready.countDown();
                try {
                    go.await();
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                    return;
                }
                for (int i = 0; i < perThread; i++) {
                    out.add(generator.nextId());
                }
            });
        }
        assertThat(ready.await(5, TimeUnit.SECONDS)).isTrue();
        go.countDown();
        pool.shutdown();
        assertThat(pool.awaitTermination(10, TimeUnit.SECONDS)).isTrue();
        assertThat(out).hasSize(threads * perThread);
        assertThat(new HashSet<>(out)).hasSize(threads * perThread);
    }
}

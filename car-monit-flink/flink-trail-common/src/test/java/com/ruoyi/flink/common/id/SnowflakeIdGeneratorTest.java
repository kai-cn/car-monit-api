/*
 * @description 统一雪花生成器（Flink 侧）单测：布局/epoch、同毫秒单调、序列溢出、时钟回拨容忍与拒绝。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage mvn -pl flink-trail-common -Dtest=SnowflakeIdGeneratorTest test
 * @dependencies JUnit 5 / AssertJ。
 */
package com.ruoyi.flink.common.id;

import org.junit.jupiter.api.Test;

import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.atomic.AtomicLong;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class SnowflakeIdGeneratorTest {

    private static final long T0 = 1_800_000_000_000L;

    @Test
    void layoutAndEpochAlignUnifiedSpec() {
        assertThat(SnowflakeIdGenerator.EPOCH_MS).isEqualTo(1_704_067_200_000L);
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                5, SnowflakeIdGenerator.EPOCH_MS, 5, () -> T0, 0L);
        long value = generator.nextId();
        SnowflakeIdGenerator.Decoded decoded = generator.decode(value);
        assertThat(decoded.timestampMs()).isEqualTo(T0);
        assertThat(decoded.workerId()).isEqualTo(5);
        assertThat(decoded.sequence()).isZero();
        assertThat(value).isEqualTo(((T0 - SnowflakeIdGenerator.EPOCH_MS) << 22) | (5L << 12));
    }

    @Test
    void monotonicAndUniqueWithinSameMillisecond() {
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                1, SnowflakeIdGenerator.EPOCH_MS, 5, () -> T0, 0L);
        Set<Long> seen = new HashSet<>();
        long previous = -1L;
        for (int i = 0; i < 4097; i++) {
            long value = generator.nextId();
            assertThat(value).isGreaterThan(previous);
            assertThat(seen.add(value)).isTrue();
            previous = value;
        }
        SnowflakeIdGenerator.Decoded last = generator.decode(previous);
        assertThat(last.timestampMs()).isEqualTo(T0 + 1);
        assertThat(last.sequence()).isZero();
    }

    @Test
    void clockBackwardsToleranceAndReject() {
        AtomicLong clock = new AtomicLong(T0);
        SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                1, SnowflakeIdGenerator.EPOCH_MS, 5, clock::get, 0L);
        long first = generator.nextId();
        clock.set(T0 - 2);
        long second = generator.nextId();
        assertThat(second).isGreaterThan(first);
        assertThat(generator.getClockBackwardsTotal()).isEqualTo(1L);
        assertThat(generator.getClockBackwardsRejectedTotal()).isZero();

        clock.set(T0 - 10_000);
        assertThatThrownBy(generator::nextId)
                .isInstanceOf(SnowflakeIdGenerator.ClockBackwardsException.class);
        assertThat(generator.getClockBackwardsRejectedTotal()).isEqualTo(1L);
    }

    @Test
    void fromConfigProducesValidWorkerId() {
        SnowflakeIdGenerator generator = SnowflakeIdGenerator.fromConfig(0);
        assertThat(generator.getWorkerId()).isBetween(0, SnowflakeIdGenerator.MAX_WORKER_ID);
        assertThat(generator.nextId()).isPositive();
        SnowflakeIdGenerator a = SnowflakeIdGenerator.fromConfig(0);
        SnowflakeIdGenerator b = SnowflakeIdGenerator.fromConfig(1);
        assertThat(((a.getWorkerId() + 1) % (SnowflakeIdGenerator.MAX_WORKER_ID + 1)))
                .isEqualTo(b.getWorkerId());
    }
}

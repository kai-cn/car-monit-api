/*
 * @description 时间解析测试。跨时区/格式混用是轨迹排序错乱的头号原因，
 *              这里锁定「带 +08:00 偏移」「无时区」「Unix 秒」三种输入的口径。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.time;

import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;

class TimeSupportTest {

    @Test
    void shouldParseOffsetIsoTime() {
        Instant instant = TimeSupport.parse("2025-10-01T10:05:45.000+08:00");
        assertThat(instant).isEqualTo(Instant.parse("2025-10-01T02:05:45Z"));
    }

    @Test
    void shouldParseDatabaseTimestampAsShanghaiTime() {
        Instant instant = TimeSupport.parse("2025-10-01 10:05:45");
        assertThat(instant).isEqualTo(Instant.parse("2025-10-01T02:05:45Z"));
    }

    @Test
    void shouldParseUnixSeconds() {
        assertThat(TimeSupport.parse("1757342183")).isEqualTo(Instant.ofEpochSecond(1757342183L));
    }

    @Test
    void shouldFormatWithBusinessOffset() {
        assertThat(TimeSupport.formatPointTime(Instant.parse("2025-10-01T02:05:45Z")))
                .isEqualTo("2025-10-01T10:05:45.000+08:00");
    }

    @Test
    void shouldReturnNullForInvalidInput() {
        assertThat(TimeSupport.parse("2025/10/01 10:05")).isNull();
        assertThat(TimeSupport.parse(null)).isNull();
    }

    /**
     * 无入口流水的轨迹 entime 为空是合法状态（BUG-05 场景），格式化必须容忍 null。
     * 旧实现直接 DateTimeFormatter.format(null) → NullPointerException: temporal，
     * 由 RedisLiveTrailSink:86 抛到算子层，直接把整个作业打成 FAILED（BUG-09）。
     */
    @Test
    void formatPointTimeShouldTolerateNull() {
        assertThat(TimeSupport.formatPointTime(null)).isNull();
        assertThat(TimeSupport.formatDbTime(null)).isNull();
        assertThat(TimeSupport.toTimestamp(null)).isNull();
    }
}

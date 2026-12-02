/*
 * @description 轨迹切分策略测试。7 天边界、出口闭合后的重开窗口、48h 兜底与点数上限
 *              直接决定轨迹是否会被错误合并/拆散，必须逐条锁定。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;

class TrailSplitPolicyTest {

    private static final long GAP_MS = 7L * 24 * 3600 * 1000;
    private static final long MAX_DURATION_MS = 48L * 3600 * 1000;
    /** 专用于隔离「断链窗口」规则的超长时长上限，避免 48h 兜底先于 7 天规则触发。 */
    private static final long LONG_MAX_DURATION_MS = 30L * 24 * 3600 * 1000;
    private static final long REOPEN_MS = 2L * 3600 * 1000;
    private static final int MAX_POINTS = 5000;

    private TrailMeta meta(Instant start, Instant last, int points, boolean closed) {
        TrailMeta meta = new TrailMeta();
        meta.setStartTime(start);
        meta.setLastPointTime(last);
        meta.setPointCount(points);
        meta.setClosed(closed);
        return meta;
    }

    @Test
    void shouldNotSplitAtExactSevenDays() {
        Instant start = Instant.parse("2026-01-01T00:00:00Z");
        TrailMeta meta = meta(start, start.plusSeconds(6 * 86400), 10, false);
        Instant event = start.plusSeconds(6 * 86400).plusMillis(GAP_MS);
        assertThat(TrailSplitPolicy.shouldSplit(meta, event, GAP_MS, LONG_MAX_DURATION_MS, REOPEN_MS, MAX_POINTS))
                .isFalse();
    }

    @Test
    void shouldSplitAfterSevenDaysAndOneMillisecond() {
        Instant start = Instant.parse("2026-01-01T00:00:00Z");
        TrailMeta meta = meta(start, start.plusSeconds(6 * 86400), 10, false);
        Instant event = start.plusSeconds(6 * 86400).plusMillis(GAP_MS + 1);
        assertThat(TrailSplitPolicy.shouldSplit(meta, event, GAP_MS, LONG_MAX_DURATION_MS, REOPEN_MS, MAX_POINTS))
                .isTrue();
    }

    @Test
    void shouldSplitOnExitThenLatePointWithinReopenWindow() {
        Instant start = Instant.parse("2026-01-01T00:00:00Z");
        TrailMeta meta = meta(start, start.plusSeconds(3600), 10, true);
        // 出口后 30 分钟补点：应重开同一轨迹，而不是新建
        assertThat(TrailSplitPolicy.shouldSplit(meta, start.plusSeconds(3600 + 1800),
                GAP_MS, MAX_DURATION_MS, REOPEN_MS, MAX_POINTS)).isFalse();
        // 出口后 3 小时才来：已超过重开窗口，应新建
        assertThat(TrailSplitPolicy.shouldSplit(meta, start.plusSeconds(3600 + 10800),
                GAP_MS, MAX_DURATION_MS, REOPEN_MS, MAX_POINTS)).isTrue();
    }

    @Test
    void shouldSplitWhenTripExceedsMaxDuration() {
        Instant start = Instant.parse("2026-01-01T00:00:00Z");
        TrailMeta meta = meta(start, start.plusSeconds(47 * 3600), 100, false);
        assertThat(TrailSplitPolicy.shouldSplit(meta, start.plusSeconds(49 * 3600),
                GAP_MS, MAX_DURATION_MS, REOPEN_MS, MAX_POINTS)).isTrue();
    }

    @Test
    void shouldSplitWhenPointLimitReached() {
        Instant start = Instant.parse("2026-01-01T00:00:00Z");
        TrailMeta meta = meta(start, start.plusSeconds(600), MAX_POINTS, false);
        assertThat(TrailSplitPolicy.shouldSplit(meta, start.plusSeconds(700),
                GAP_MS, MAX_DURATION_MS, REOPEN_MS, MAX_POINTS)).isTrue();
    }

    @Test
    void shouldDetectTooOldEvent() {
        Instant start = Instant.parse("2026-01-10T00:00:00Z");
        TrailMeta meta = meta(start, start.plusSeconds(600), 5, false);
        assertThat(TrailSplitPolicy.isTooOld(meta, start.minusMillis(GAP_MS + 1000), GAP_MS)).isTrue();
        assertThat(TrailSplitPolicy.isTooOld(meta, start.minusMillis(GAP_MS - 1000), GAP_MS)).isFalse();
    }
}

/*
 * @description 毒丸熔断器（BUG-06 第二层）。
 *              单条毒丸已由「批量失败 → 逐条隔离」兜住；但如果上游格式漂移导致大面积拒绝，
 *              旧逻辑只会静默丢弃——指标上看得见、链路上无告警、数据悄悄消失。
 *              滑动窗口统计最近 N 条记录的拒绝率，超过阈值且样本量足够时触发熔断：
 *              抛异常使作业失败（checkpoint 重启 + 告警介入），宁可停机也不要静默吞数据。
 *              代价与取舍：若拒绝源是确定性的（如整批同一格式错误），重启回放会再次熔断，
 *              作业呈「重启-熔断」循环——这正是设计意图（保持红色、逼人介入），而非缺陷。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.job.sink;

import java.io.Serializable;

/**
 * 拒绝率滑动窗口熔断。
 */
public class RejectionCircuitBreaker implements Serializable {

    private static final long serialVersionUID = 1L;

    private final boolean[] window;
    private final int minEvents;
    private final double rejectRatio;
    private int cursor;
    private int filled;
    private int okCount;
    private int rejectCount;
    private long totalSamples;

    public RejectionCircuitBreaker(int windowSize, int minEvents, double rejectRatio) {
        if (windowSize <= 0 || minEvents <= 0 || rejectRatio <= 0 || rejectRatio > 1) {
            throw new IllegalArgumentException("非法熔断参数: window=" + windowSize
                    + ", minEvents=" + minEvents + ", rejectRatio=" + rejectRatio);
        }
        this.window = new boolean[windowSize];
        this.minEvents = minEvents;
        this.rejectRatio = rejectRatio;
    }

    /** 记录一条成功写入。 */
    public void recordOk() {
        slide(true);
    }

    /** 记录一条被拒绝（预校验或数据库级）。 */
    public void recordReject() {
        slide(false);
    }

    private void slide(boolean ok) {
        if (filled >= window.length) {
            // 槽位已被真实样本占用：先减去被覆盖的旧值
            if (window[cursor]) {
                okCount--;
            } else {
                rejectCount--;
            }
        } else {
            filled++;
        }
        window[cursor] = ok;
        cursor = (cursor + 1) % window.length;
        if (ok) {
            okCount++;
        } else {
            rejectCount++;
        }
        totalSamples++;
    }

    /**
     * 是否应触发熔断：窗口已填满到最小样本量，且拒绝率达到阈值。
     */
    public boolean tripped() {
        int sampled = okCount + rejectCount;
        if (sampled < minEvents) {
            return false;
        }
        return (double) rejectCount / sampled >= rejectRatio;
    }

    /** 窗口内已采样条数（测试与指标用）。 */
    public int sampled() {
        return okCount + rejectCount;
    }

    /** 窗口内拒绝条数。 */
    public int rejectCount() {
        return rejectCount;
    }

    /** 窗口内成功条数。 */
    public int okCount() {
        return okCount;
    }

    /** 累计采样条数（跨窗口）。 */
    public long totalSamples() {
        return totalSamples;
    }
}

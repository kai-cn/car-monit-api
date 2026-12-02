/*
 * @description 轨迹切分策略。把「什么情况下开始一条新轨迹」从算子中抽出来，
 *              一是便于单元测试覆盖 7 天边界、出口闭合、48h 兜底等分支，
 *              二是让运营参数调整有唯一事实来源。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import java.time.Instant;

/**
 * 轨迹切分规则。
 *
 * <p>规则优先级：已闭合且超出重开窗口 → 断链超窗 → 超最大时长 → 超点数上限。
 * 恰好等于阈值时不切分（与设计文档「严格大于 7 天才切分」一致）。</p>
 */
public final class TrailSplitPolicy {

    private TrailSplitPolicy() {
    }

    /**
     * 判断新事件是否应开启一条新轨迹。
     *
     * @param meta           当前轨迹元数据
     * @param eventTime      新事件业务时间
     * @param gapMs          断链阈值（默认 7 天）
     * @param maxDurationMs  单条轨迹最大时长（默认 48h）
     * @param reopenWindowMs 出口闭合后的重开窗口（默认 2h）
     * @param maxPoints      单条轨迹最大点数
     */
    public static boolean shouldSplit(TrailMeta meta, Instant eventTime, long gapMs,
                                      long maxDurationMs, long reopenWindowMs, int maxPoints) {
        long gap = eventTime.toEpochMilli() - meta.getLastPointTime().toEpochMilli();
        if (meta.isClosed()) {
            return gap > reopenWindowMs;
        }
        if (gap > gapMs) {
            return true;
        }
        if (eventTime.toEpochMilli() - meta.getStartTime().toEpochMilli() > maxDurationMs) {
            return true;
        }
        return meta.getPointCount() >= maxPoints;
    }

    /**
     * 判断事件是否过旧（早于当前轨迹起点超过一个断链窗口）。
     * 这类事件无法可靠归属，应进入迟到队列由离线补算处理，而不是硬塞进当前轨迹。
     */
    public static boolean isTooOld(TrailMeta meta, Instant eventTime, long gapMs) {
        return eventTime.toEpochMilli() < meta.getStartTime().toEpochMilli() - gapMs;
    }
}

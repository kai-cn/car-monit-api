package com.ruoyi.base.portal.adapter.toll;

/**
 * 双跑比对的一条结果。
 *
 * <p>为什么把"差多少"也记下来，而不是只记"不一致"：影子期的目标是**7 天 0 未解释差异**，
 * 运维需要区分三类：真差异（口径错）、浮点/换算差（可解释）、单边缺失（数据没到）。
 * 只记一个 boolean，第二天没人能复盘。
 *
 * @param group   指标组
 * @param field   响应字段名
 * @param gold    Gold 值（null 表示 Gold 未返回该字段）
 * @param legacy  旧链路值（null 表示旧链路未返回该字段）
 * @param diff    绝对差（单边缺失时为 null）
 * @param tolerance 该字段允许的容差（金额字段为 0）
 * @param verdict MATCH / DIVERGED / MISSING_GOLD / MISSING_LEGACY
 */
public record ShadowComparison(
        String group,
        String field,
        Double gold,
        Double legacy,
        Double diff,
        double tolerance,
        Verdict verdict) {

    public enum Verdict {
        MATCH,
        DIVERGED,
        MISSING_GOLD,
        MISSING_LEGACY
    }

    public boolean explained() {
        return verdict == Verdict.MATCH;
    }
}

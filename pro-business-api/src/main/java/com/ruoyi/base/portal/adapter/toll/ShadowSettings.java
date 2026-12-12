package com.ruoyi.base.portal.adapter.toll;

/**
 * 双跑开关与容差。
 *
 * <p>默认值的选择：
 * <ul>
 *   <li>{@code enabled=false}：默认走旧链路。切流量的开关默认必须是"不改变现状"，
 *       否则一次误发布就是"门户改用没人验证过的数据源"。</li>
 *   <li>{@code toleranceFen=0}：金额一分都不能差。设成 1 分，看起来宽容，
 *       实际会把"四舍五入口径不同"这种真缺陷吞掉——金额差异在月末会变成对不上账。</li>
 *   <li>{@code toleranceRel=0.001}：非金额指标允许 0.1%，覆盖浮点与采样噪声。</li>
 * </ul>
 *
 * @param enabled      是否启用双跑（关闭时直接读旧链路，即"开关 off 能回旧读"）
 * @param toleranceFen 金额字段容差（分），生产必须是 0
 * @param toleranceRel 非金额字段相对容差
 */
public record ShadowSettings(boolean enabled, long toleranceFen, double toleranceRel) {

    public static ShadowSettings disabled() {
        return new ShadowSettings(false, 0L, 0.001);
    }

    public static ShadowSettings shadow() {
        return new ShadowSettings(true, 0L, 0.001);
    }

    public double toleranceFor(TollMetricField field, double goldValue) {
        if (field != null && field.moneyInFen()) {
            return toleranceFen;
        }
        return Math.max(toleranceFen, Math.abs(goldValue) * toleranceRel);
    }
}

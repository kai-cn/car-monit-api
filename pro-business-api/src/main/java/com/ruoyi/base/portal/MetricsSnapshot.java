package com.ruoyi.base.portal;

import java.time.Instant;
import java.util.Map;

/**
 * 一次指标查询的结果，<b>连同它的元数据一起返回</b>。
 *
 * <p>数据与元数据绑在一个对象里，是为了让"忘了带 asOf"在编译期就不可能：
 * 只要返回数字，就一定带着这个数字是什么时候的、从哪来的。
 *
 * @param data          端点契约里的 {@code data} 部分
 * @param asOf          数据截止时刻
 * @param dataCutoff    数据源承诺的完整截止时刻
 * @param source        GOLD_DWS/ONLINE_DB/ES/STARROCKS/REDIS
 * @param freshnessTier REALTIME/FIVE_MIN/HOURLY/DAILY
 * @param partial       是否部分数据
 * @param stale         是否超出承诺新鲜度
 * @param degradeLevel  降级档位（L0 表示没降级）
 * @param quality       质量标记
 */
public record MetricsSnapshot(
        Map<String, Object> data,
        Instant asOf,
        Instant dataCutoff,
        String source,
        String freshnessTier,
        boolean partial,
        boolean stale,
        DegradeLevel degradeLevel,
        PortalMeta.Quality quality) {

    /**
     * 降级阶梯（L0–L5）。
     *
     * <p>每一档都必须仍然带 {@code asOf} 与 {@code source}：降级允许"旧一点"，
     * 不允许"看起来像没有数据"。
     */
    public enum DegradeLevel {
        /** 正常：Gold 表，按承诺新鲜度。 */
        L0,
        /** Gold 延迟，回退到上一窗口的 Gold 快照（仍带 asOf）。 */
        L1,
        /** Gold 不可用，回退在线库（ONLINE_DB，通常只覆盖当日）。 */
        L2,
        /** 在线库也慢，回退 ES 聚合（近似值，approximate=true）。 */
        L3,
        /** 只剩缓存快照（可能 stale）。 */
        L4,
        /** 全部不可用：<b>返回 503，不返回数字</b>。 */
        L5;

        public boolean degraded() {
            return this != L0;
        }
    }
}

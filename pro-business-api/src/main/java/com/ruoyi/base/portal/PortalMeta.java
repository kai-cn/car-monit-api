package com.ruoyi.base.portal;

import java.time.Instant;

/**
 * 响应元数据（OpenAPI {@code Meta}）。<b>每个 200 响应都必须带全</b>。
 *
 * <p>为什么元数据不能省：门户上"0 辆车"和"数据没到"长得一模一样。
 * 前端只能靠 {@code asOf}/{@code stale}/{@code degraded} 区分，
 * 少了任何一个，运维就得靠人肉对时间。
 *
 * @param requestId     请求 id，与日志、错误体一致
 * @param asOf          数据截止时刻（<b>不是</b>请求时刻）
 * @param source        实际数据源：GOLD_DWS/ONLINE_DB/ES/STARROCKS/REDIS
 * @param freshnessTier 新鲜度档位：REALTIME/FIVE_MIN/HOURLY/DAILY
 * @param dataCutoff    该数据源承诺的完整截止时刻；{@code asOf < dataCutoff} 说明还缺一段
 * @param isPartial     是否部分数据（例如只覆盖了部分机构）
 * @param stale         是否超过承诺的新鲜度
 * @param degraded      是否处于降级路径（L1–L5）
 * @param quality       质量标记
 */
public record PortalMeta(
        String requestId,
        Instant asOf,
        String source,
        String freshnessTier,
        Instant dataCutoff,
        boolean isPartial,
        boolean stale,
        boolean degraded,
        Quality quality) {

    /**
     * 质量标记。
     *
     * @param status        OK/WARN/DEGRADED
     * @param lateEventCount 迟到事件数（窗口外到达，已计入但可能影响口径）
     * @param approximate  是否近似值（如 HLL 去重、采样）
     * @param metricVersion 指标口径版本，用于双跑比对
     */
    public record Quality(String status, long lateEventCount, boolean approximate, String metricVersion) {
    }
}

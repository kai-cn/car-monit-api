package com.ruoyi.base.portal;

import java.util.Set;

/**
 * 数据源未接入时的默认实现：<b>503，不返回数字</b>。
 *
 * <p>故意不做"返回 0"的兜底。0 会被前端画成一条平滑的曲线、被值班当成"今天没车"，
 * 而真相是"指标还没算出来"。这类"静默错误"比报错贵得多——报错五分钟就有人修，
 * 假 0 可能挂到月底对账才发现。
 *
 * <p>接入真实数据源（T-16 双读 Adapter）时替换这个 Bean 即可，Controller 不用动。
 */
public class UnavailableMetricsSource implements MetricsSource {

    private final String reason;

    public UnavailableMetricsSource(String reason) {
        this.reason = reason;
    }

    @Override
    public MetricsSnapshot fetch(String metricId, MetricsQuery query, Set<String> orgScopes) {
        throw PortalException.unavailable("指标 " + metricId + " 暂无可用数据源：" + reason);
    }
}

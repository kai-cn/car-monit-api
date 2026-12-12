package com.ruoyi.base.portal;

import java.util.Set;

/**
 * 指标数据源。实现按降级阶梯自己决定用 Gold / 在线库 / ES / 缓存。
 *
 * <p>约定：<b>查不到数据要返回空集合 + 真实 asOf</b>，不要抛异常；
 * 只有"确实拿不到"才抛 {@link PortalErrorCode#DATA_UNAVAILABLE}。
 * 两者混起来，前端就永远分不清"今天没车"和"今天没数"。
 */
public interface MetricsSource {

    /**
     * @param metricId 指标 id（{@code highway.overview} 等），与指标注册表口径一致
     * @param query    已校验的查询
     * @param orgScopes 已求交的机构范围（实现必须用它过滤，不能信 query.orgCodes）
     */
    MetricsSnapshot fetch(String metricId, MetricsQuery query, Set<String> orgScopes);
}

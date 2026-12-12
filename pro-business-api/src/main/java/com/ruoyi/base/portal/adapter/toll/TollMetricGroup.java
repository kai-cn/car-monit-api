package com.ruoyi.base.portal.adapter.toll;

import java.util.List;

/**
 * 一个 Portal 指标组（{@code PortalEndpoint.metricGroup()}）在 Gold 上的取数定义。
 *
 * <p>组而不是"单指标"：{@code highway/overview} 一次要返回 4 个数，来自 4 张 Gold 表。
 * 若按字段逐个取数，前端一次请求会打 4 次库，且四个数来自四个时刻——
 * 用户看到的"总览"其实拼自四个时间点。这里按组一次组装、共用一个 {@code asOf}。
 *
 * @param group         指标组，与端点枚举逐字一致
 * @param freshnessTier 新鲜度档位（REALTIME/FIVE_MIN/HOURLY/DAILY）
 * @param fields        字段清单
 */
public record TollMetricGroup(String group, String freshnessTier, List<TollMetricField> fields) {

    public TollMetricGroup {
        fields = List.copyOf(fields);
    }
}

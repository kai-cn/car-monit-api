package com.ruoyi.base.portal.adapter.toll;

import com.ruoyi.base.portal.PortalException;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * Gold 取数白名单（T-16 首个域：收费）。
 *
 * <p>三条硬规则：
 * <ol>
 *   <li><b>标识符只来自这里</b>：表名、列名、时间列全部硬编码，外部输入只能进 {@code ?}；</li>
 *   <li><b>比率列只能 AVG</b>：{@code province_online_rate} 是 0–1 的比率，跨日 SUM 会得到 4.7，
 *       前端画出来是"在线率 470%"，而且没有任何报错；</li>
 *   <li><b>没有登记的组就 503</b>：不猜表名、不模糊匹配、不"先查查看"。
 *       猜错的代价是拿到一张空表当"今天没车"，比报错贵得多。</li>
 * </ol>
 *
 * <p>口径来源：{@code appendix/C-指标注册表.csv}（metricId）+ {@code v1.0/03} §4.4（Gold 表结构）。
 * 两处的一致性由 {@code TollGoldCatalogTest} 与 {@code tools/unified-platform/gold_metric_parity.py} 双向校验。
 */
public final class TollGoldCatalog {

    public static final String GROUP_HIGHWAY_OVERVIEW = "highway.overview";
    public static final String GROUP_TOLL_SUMMARY = "toll.summary";

    private static final Map<String, TollMetricGroup> GROUPS = build();

    private TollGoldCatalog() {
    }

    private static Map<String, TollMetricGroup> build() {
        Map<String, TollMetricGroup> map = new LinkedHashMap<String, TollMetricGroup>();

        map.put(GROUP_HIGHWAY_OVERVIEW, new TollMetricGroup(
                GROUP_HIGHWAY_OVERVIEW,
                "DAILY",
                List.of(
                        new TollMetricField("totalFlow", "highway.overview.total_flow",
                                "dws_gantry_traffic_5m", "total_flow_cnt",
                                TollMetricField.Aggregate.SUM, "gantry_id", "window_start", false,
                                TollMetricField.ValueType.LONG, 1),
                        new TollMetricField("receivedFeeFen", "highway.overview.received_fee",
                                "dws_toll_fee_1d", "province_fee_fen",
                                TollMetricField.Aggregate.SUM, "station_id", "business_date", true,
                                TollMetricField.ValueType.LONG, 1),
                        new TollMetricField("incidentCount", "highway.overview.incident_count",
                                "dws_incident_1d", "province_incident_cnt",
                                TollMetricField.Aggregate.SUM, "section_code", "business_date", true,
                                TollMetricField.ValueType.LONG, 1),
                        new TollMetricField("equipmentOnlineRate", "highway.overview.equipment_online_rate",
                                "dws_equipment_availability_1d", "province_online_rate",
                                TollMetricField.Aggregate.AVG, "org_code", "business_date", true,
                                TollMetricField.ValueType.DOUBLE, 1))));

        map.put(GROUP_TOLL_SUMMARY, new TollMetricGroup(
                GROUP_TOLL_SUMMARY,
                "DAILY",
                List.of(
                        new TollMetricField("receivedFeeFen", "toll.summary.received_fee",
                                "dws_toll_fee_1d", "fee_fen",
                                TollMetricField.Aggregate.SUM, null, "business_date", true,
                                TollMetricField.ValueType.LONG, 1),
                        new TollMetricField("transactionCount", "toll.summary.transaction_count",
                                "dws_toll_fee_1d", "transaction_cnt",
                                TollMetricField.Aggregate.SUM, null, "business_date", true,
                                TollMetricField.ValueType.LONG, 1))));

        return Map.copyOf(map);
    }

    public static Optional<TollMetricGroup> find(String group) {
        if (group == null) {
            return Optional.empty();
        }
        return Optional.ofNullable(GROUPS.get(group));
    }

    /**
     * 取组定义；未接入的组直接 503。
     *
     * <p>注意这里抛的是 {@code DATA_UNAVAILABLE} 而不是 404：端点存在、只是数据没接上，
     * 404 会让前端把"暂时没数"当成"这个功能不存在"。
     */
    public static TollMetricGroup require(String group) {
        return find(group).orElseThrow(() -> PortalException.unavailable(
                "指标组 " + group + " 尚未接入 Gold 取数（T-16 当前仅覆盖收费域："
                        + GROUP_HIGHWAY_OVERVIEW + " / " + GROUP_TOLL_SUMMARY + "）"));
    }

    /** 全部已接入组，供门禁与文档生成使用。 */
    public static Map<String, TollMetricGroup> groups() {
        return GROUPS;
    }

    /** 该组是否存在"非加性字段"（比率/百分比），用于把 partial 标记说清楚。 */
    public static boolean hasNonAdditive(String group) {
        TollMetricGroup g = GROUPS.get(group);
        if (g == null) {
            return false;
        }
        return g.fields().stream().anyMatch(f -> f.aggregate() == TollMetricField.Aggregate.AVG)
                || GROUP_TOLL_SUMMARY.equals(group);
    }
}

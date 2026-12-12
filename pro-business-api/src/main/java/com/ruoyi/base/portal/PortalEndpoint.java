package com.ruoyi.base.portal;

/**
 * Portal 端点清单，与 {@code appendix/F-portal-metrics-openapi.yaml} 的 {@code paths} 一一对应。
 *
 * <p>把路径写成枚举而不是散在 {@code @PostMapping} 里，是为了让"契约与实现是否一致"
 * 变成一次<b>集合比较</b>（见 {@code tools/unified-platform/portal_parity.py}）：
 * 注解里的字符串没法被程序读出来对账，枚举可以。
 *
 * <p>{@code metricGroup} 与指标注册表的 {@code metricId} 前缀一致
 * （如 {@code highway.overview} 对应 {@code highway.overview.total_flow} 等 4 条），
 * 数据源按组取数，不按字段名硬编码。
 */
public enum PortalEndpoint {

    HIGHWAY_OVERVIEW("/api/v1/portal/metrics/highway/overview", "highway.overview",
            PortalQueryValidator.Kind.METRICS),
    TRAFFIC_FLOW("/api/v1/portal/metrics/traffic/flow", "traffic.flow",
            PortalQueryValidator.Kind.METRICS),
    TRAFFIC_RANK("/api/v1/portal/metrics/traffic/rank", "traffic.rank",
            PortalQueryValidator.Kind.RANK),
    TOLL_SUMMARY("/api/v1/portal/metrics/toll/summary", "toll.summary",
            PortalQueryValidator.Kind.TOLL),
    BOUNDARY_SUMMARY("/api/v1/portal/metrics/boundary/summary", "boundary.summary",
            PortalQueryValidator.Kind.BOUNDARY),
    SERVICE_AREA_SUMMARY("/api/v1/portal/metrics/service-area/summary", "service_area.summary",
            PortalQueryValidator.Kind.SERVICE_AREA),
    TRAFFIC_INCIDENTS("/api/v1/portal/metrics/traffic/incidents", "traffic.incidents",
            PortalQueryValidator.Kind.INCIDENT),
    EQUIPMENT_AVAILABILITY("/api/v1/portal/metrics/equipment/availability", "equipment.availability",
            PortalQueryValidator.Kind.EQUIPMENT),
    EVENT_SEARCH("/api/v1/portal/events/search", "events.search",
            PortalQueryValidator.Kind.SEARCH),
    VEHICLE_TRAJECTORY("/api/v1/portal/vehicles/trajectory", "vehicles.trajectory",
            PortalQueryValidator.Kind.TRAJECTORY);

    private final String path;
    private final String metricGroup;
    private final PortalQueryValidator.Kind kind;

    PortalEndpoint(String path, String metricGroup, PortalQueryValidator.Kind kind) {
        this.path = path;
        this.metricGroup = metricGroup;
        this.kind = kind;
    }

    public String path() {
        return path;
    }

    public String metricGroup() {
        return metricGroup;
    }

    public PortalQueryValidator.Kind kind() {
        return kind;
    }

    /** 按路径反查；未知路径返回 {@code null}，由调用方决定 404。 */
    public static PortalEndpoint fromPath(String path) {
        if (path == null) {
            return null;
        }
        String normalized = path.length() > 1 && path.endsWith("/")
                ? path.substring(0, path.length() - 1) : path;
        for (PortalEndpoint endpoint : values()) {
            if (endpoint.path.equals(normalized)) {
                return endpoint;
            }
        }
        return null;
    }
}

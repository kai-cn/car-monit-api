package com.ruoyi.base.portal;

import com.ruoyi.base.auth.OrgScopeGuard;
import com.ruoyi.base.rollout.DomainSwitches;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.boot.autoconfigure.condition.ConditionalOnWebApplication;
import org.springframework.boot.web.servlet.FilterRegistrationBean;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.Ordered;

/**
 * Portal 装配。
 *
 * <p>{@link MetricsSource} 现在是 {@link UnavailableMetricsSource}：接口层、校验、鉴权、
 * 元数据全部就位，唯独取数还没有 Gold 表可读（T-09/T-13 的产物）。
 * 这不是"留个 TODO"，而是<b>刻意让未接入状态表现为 503</b>——
 * 换成返回 0 的实现，前端会把它画成一条平滑曲线，没人会发现指标没算。
 * 接入 T-16 双读 Adapter 时替换这个 Bean，Controller 与测试都不用改。
 */
@Configuration
public class PortalConfig {

    /**
     * 未接入 Gold 时的默认数据源。{@code traffic.portal.toll.gold.enabled=true} 时由
     * {@code TollAdapterConfig} 提供真正的 Gold 读实现，这里让位（否则同类型两个 Bean 冲突）。
     */
    @Bean
    @ConditionalOnProperty(name = "traffic.portal.toll.gold.enabled", havingValue = "false", matchIfMissing = true)
    public MetricsSource metricsSource() {
        return new UnavailableMetricsSource("Gold 指标表尚未接入（依赖 T-09/T-13 产出）");
    }

    /** 六域灰度开关：{@code traffic.rollout.<domain>=off|shadow|on}，缺省 OFF。 */
    @Bean
    public DomainSwitches domainSwitches(org.springframework.core.env.Environment environment) {
        return DomainSwitches.from(environment);
    }

    @Bean
    public PortalMetricsService portalMetricsService(MetricsSource metricsSource,
                                                     PortalQueryValidator validator,
                                                     OrgScopeGuard orgScopeGuard,
                                                     DomainSwitches domainSwitches) {
        return new PortalMetricsService(metricsSource, validator, orgScopeGuard, domainSwitches);
    }

    /**
     * 冻结端点的元数据头。默认 {@code ONLINE_DB} / {@code L2}：
     * 现状就是读在线库，而在线库是 Gold 的回退档。
     */
    @Bean
    @ConditionalOnWebApplication(type = ConditionalOnWebApplication.Type.SERVLET)
    public FilterRegistrationBean<BigscreenHeaderFilter> bigscreenHeaderFilter(
            @Value("${traffic.portal.bigscreen-source:BACKEND_LEGACY_DB}") String source,
            @Value("${traffic.portal.bigscreen-degrade:L2}") String degrade,
            @Value("${traffic.portal.metric-version:v1.0.0}") String metricVersion) {
        FilterRegistrationBean<BigscreenHeaderFilter> registration =
                new FilterRegistrationBean<BigscreenHeaderFilter>(
                        new BigscreenHeaderFilter(source, degrade, metricVersion));
        registration.setName("bigscreenHeaderFilter");
        registration.setUrlPatterns(java.util.List.of("/api/v1/bigscreen/*"));
        registration.setOrder(Ordered.LOWEST_PRECEDENCE - 200);
        return registration;
    }
}

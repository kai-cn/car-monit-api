package com.ruoyi.base.portal.adapter.toll;

import com.ruoyi.base.portal.MetricsSource;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.env.Environment;

import java.sql.DriverManager;
import java.time.Clock;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * T-16 装配：Gold 读 + 旧链路对照 + 双跑开关。
 *
 * <p>默认关闭（{@code traffic.portal.toll.gold.enabled=false}），此时 {@code PortalConfig}
 * 仍注入 {@code UnavailableMetricsSource}，行为与第四轮完全一致——<b>发布不改现状</b>。
 * 打开后：
 * <ul>
 *   <li>{@code gold.enabled=true}：Portal 走 Gold；</li>
 *   <li>{@code shadow.enabled=true}：同时读旧链路并比对（影子期）；</li>
 *   <li>{@code shadow.enabled=false}：只读 Gold（影子期通过后的稳态）。</li>
 * </ul>
 *
 * <p>回滚顺序：先关 {@code shadow}（停止比对，仍读 Gold）→ 再关 {@code gold}（回旧读）。
 * 反过来的话，会有一段时间既没有 Gold 也没有对照。
 */
@Configuration
@ConditionalOnProperty(name = "traffic.portal.toll.gold.enabled", havingValue = "true")
public class TollAdapterConfig {

    @Bean
    public MetricsSource metricsSource(
            @Value("${traffic.portal.toll.gold.jdbc-url}") String url,
            @Value("${traffic.portal.toll.gold.username:}") String username,
            @Value("${traffic.portal.toll.gold.password:}") String password,
            @Value("${traffic.portal.toll.shadow.enabled:false}") boolean shadowEnabled,
            @Value("${traffic.portal.toll.shadow.tolerance-fen:0}") long toleranceFen,
            @Value("${traffic.portal.toll.shadow.tolerance-rel:0.001}") double toleranceRel,
            @Value("${traffic.portal.toll.metric-version:v1.0.0}") String metricVersion,
            Environment environment) {

        ConnectionFactory goldConnections = () -> DriverManager.getConnection(url, username, password);
        MetricsSource gold = new JdbcGoldMetricsSource(goldConnections, Clock.systemUTC(), metricVersion);

        MetricsSource legacy = legacySource(environment);
        ShadowSettings settings = shadowEnabled
                ? new ShadowSettings(true, toleranceFen, toleranceRel)
                : ShadowSettings.disabled();

        if (legacy == null) {
            // 没配旧链路就没有"双读"可言：直接返回 Gold，而不是假装在比对。
            return shadowEnabled ? new ShadowReadMetricsSource(gold, null, settings, new LoggingShadowAudit())
                    : gold;
        }
        return new ShadowReadMetricsSource(gold, legacy, settings, new LoggingShadowAudit());
    }

    private MetricsSource legacySource(Environment environment) {
        String url = environment.getProperty("traffic.portal.toll.legacy.jdbc-url");
        if (url == null || url.isBlank()) {
            return null;
        }
        String username = environment.getProperty("traffic.portal.toll.legacy.username", "");
        String password = environment.getProperty("traffic.portal.toll.legacy.password", "");
        Map<String, String> sqlByGroup = new LinkedHashMap<String, String>();
        for (String group : TollGoldCatalog.groups().keySet()) {
            String sql = environment.getProperty("traffic.portal.toll.legacy.sql." + group);
            if (sql != null && !sql.isBlank()) {
                sqlByGroup.put(group, sql);
            }
        }
        ConnectionFactory legacyConnections = () -> DriverManager.getConnection(url, username, password);
        return new SqlTemplateMetricsSource(legacyConnections, sqlByGroup, Clock.systemUTC(), "DAILY");
    }
}

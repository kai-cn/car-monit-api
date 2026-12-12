package com.ruoyi.base.portal.adapter.toll;

import com.ruoyi.base.portal.MetricsQuery;
import com.ruoyi.base.portal.MetricsSnapshot;
import com.ruoyi.base.portal.MetricsSource;
import com.ruoyi.base.portal.PortalException;
import com.ruoyi.base.portal.PortalMeta;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.Map;
import java.util.Optional;
import java.util.Set;

/**
 * 双读 Adapter：Gold 为主、旧链路为影，两条都读、只返回一条。
 *
 * <p>三种模式（由 {@link ShadowSettings#enabled()} 决定）：
 * <ol>
 *   <li><b>关闭</b>：直接读旧链路。上线第一天的回滚手段就是这个开关，
 *       它必须能在不发布代码的情况下生效。</li>
 *   <li><b>影子</b>：读 Gold 并返回，同时读旧链路做比对，差异进审计。
 *       影子期 7 天 0 未解释差异，才允许把 Gold 提为主。</li>
 *   <li><b>降级</b>：Gold 失败时自动回旧链路（L2 / ONLINE_DB），
 *       并在质量标记里写 {@code DEGRADED}——<b>降级必须留痕</b>，
 *       否则"今天门户的数怎么比昨天少"永远查不出是走了回退路径。</li>
 * </ol>
 *
 * <p>为什么 Gold 与旧链路不一致时仍然返回 Gold：Gold 是指标口径的唯一权威
 * （{@code appendix/C} 的分子分母），旧链路是"历史实现"。差异的正确处置是
 * <b>记录 + 告警 + 修旧链路或修口径</b>，而不是让线上数据随两条链路的抖动来回跳。
 */
public class ShadowReadMetricsSource implements MetricsSource {

    private static final Logger log = LoggerFactory.getLogger(ShadowReadMetricsSource.class);

    private final MetricsSource gold;
    private final MetricsSource legacy;
    private final ShadowSettings settings;
    private final ShadowAudit audit;

    public ShadowReadMetricsSource(MetricsSource gold, MetricsSource legacy,
                                   ShadowSettings settings, ShadowAudit audit) {
        this.gold = gold;
        this.legacy = legacy;
        this.settings = settings == null ? ShadowSettings.disabled() : settings;
        this.audit = audit == null ? ShadowAudit.noop() : audit;
    }

    @Override
    public MetricsSnapshot fetch(String metricId, MetricsQuery query, Set<String> orgScopes) {
        if (!settings.enabled()) {
            if (legacy == null) {
                throw PortalException.unavailable("双跑未启用且未配置旧链路数据源：" + metricId);
            }
            return legacy.fetch(metricId, query, orgScopes);
        }

        MetricsSnapshot goldSnapshot;
        try {
            goldSnapshot = gold.fetch(metricId, query, orgScopes);
        } catch (RuntimeException goldFailure) {
            return fallback(metricId, query, orgScopes, goldFailure);
        }

        if (legacy == null) {
            return goldSnapshot;
        }
        try {
            MetricsSnapshot legacySnapshot = legacy.fetch(metricId, query, orgScopes);
            boolean diverged = compare(metricId, goldSnapshot.data(), legacySnapshot.data());
            return diverged ? withWarn(goldSnapshot) : goldSnapshot;
        } catch (RuntimeException legacyFailure) {
            // 旧链路读不到不影响对外结果，但必须留痕：影子期旧链路挂了却没人知道，
            // 等于这 7 天白跑。
            log.warn("[Portal] 双跑旧链路读取失败 group={} cause={}", metricId, legacyFailure.toString());
            audit.record(new ShadowComparison(metricId, "*", null, null, null, 0,
                    ShadowComparison.Verdict.MISSING_LEGACY));
            return goldSnapshot;
        }
    }

    private MetricsSnapshot fallback(String group, MetricsQuery query, Set<String> orgScopes,
                                     RuntimeException goldFailure) {
        audit.record(new ShadowComparison(group, "*", null, null, null, 0,
                ShadowComparison.Verdict.MISSING_GOLD));
        if (legacy == null) {
            throw goldFailure instanceof PortalException pe ? pe
                    : PortalException.unavailable("Gold 不可用且未配置旧链路：" + group);
        }
        try {
            MetricsSnapshot snapshot = legacy.fetch(group, query, orgScopes);
            log.warn("[Portal] Gold 不可用，回退旧链路 group={} cause={}", group, goldFailure.toString());
            return new MetricsSnapshot(
                    snapshot.data(), snapshot.asOf(), snapshot.dataCutoff(),
                    "ONLINE_DB", snapshot.freshnessTier(), snapshot.partial(), snapshot.stale(),
                    MetricsSnapshot.DegradeLevel.L2,
                    new PortalMeta.Quality("DEGRADED", 0, snapshot.quality().approximate(),
                            snapshot.quality().metricVersion()));
        } catch (RuntimeException legacyFailure) {
            throw PortalException.unavailable("Gold 与旧链路均不可用：" + group);
        }
    }

    /**
     * 逐字段比对。
     *
     * @return 是否存在未解释差异（DIVERGED / MISSING_*）
     */
    boolean compare(String group, Map<String, Object> goldData, Map<String, Object> legacyData) {
        Optional<TollMetricGroup> definition = TollGoldCatalog.find(group);
        boolean diverged = false;
        if (definition.isEmpty()) {
            return false;
        }
        for (TollMetricField field : definition.get().fields()) {
            Double g = number(goldData.get(field.responseField()));
            Double l = number(legacyData.get(field.responseField()));
            ShadowComparison comparison;
            if (g == null && l == null) {
                continue;
            } else if (g == null) {
                comparison = new ShadowComparison(group, field.responseField(), null, l, null, 0,
                        ShadowComparison.Verdict.MISSING_GOLD);
            } else if (l == null) {
                comparison = new ShadowComparison(group, field.responseField(), g, null, null,
                        settings.toleranceFor(field, g), ShadowComparison.Verdict.MISSING_LEGACY);
            } else {
                double diff = Math.abs(g - l);
                double tolerance = settings.toleranceFor(field, g);
                comparison = new ShadowComparison(group, field.responseField(), g, l, diff, tolerance,
                        diff <= tolerance ? ShadowComparison.Verdict.MATCH : ShadowComparison.Verdict.DIVERGED);
            }
            audit.record(comparison);
            if (!comparison.explained()) {
                diverged = true;
            }
        }
        return diverged;
    }

    private static MetricsSnapshot withWarn(MetricsSnapshot snapshot) {
        PortalMeta.Quality quality = snapshot.quality();
        return new MetricsSnapshot(snapshot.data(), snapshot.asOf(), snapshot.dataCutoff(),
                snapshot.source(), snapshot.freshnessTier(), snapshot.partial(), snapshot.stale(),
                snapshot.degradeLevel(),
                new PortalMeta.Quality("WARN", quality.lateEventCount(), quality.approximate(),
                        quality.metricVersion()));
    }

    private static Double number(Object raw) {
        if (raw instanceof Number n) {
            return n.doubleValue();
        }
        if (raw instanceof String s && !s.isBlank()) {
            try {
                return Double.valueOf(s.trim());
            } catch (NumberFormatException ignored) {
                return null;
            }
        }
        return null;
    }
}

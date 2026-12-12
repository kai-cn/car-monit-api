package com.ruoyi.base.portal;

import com.ruoyi.base.auth.AuthErrorWriter;
import com.ruoyi.base.auth.OrgScopeGuard;
import com.ruoyi.base.auth.PortalPrincipal;
import com.ruoyi.base.rollout.DomainSwitches;
import jakarta.servlet.http.HttpServletRequest;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

/**
 * 指标查询编排：校验 → 求交 → 取数 → 装元数据。
 *
 * <p>顺序不能变：<b>先求交再取数</b>。反过来（先查再过滤）会出现两个问题——
 * 一是性能上把全省数据拉进内存，二是任何一处漏过滤就是越权。
 */
public class PortalMetricsService {

    private static final Logger log = LoggerFactory.getLogger(PortalMetricsService.class);

    public static final String SCOPE_READ = "lake:read";

    private final MetricsSource source;
    private final PortalQueryValidator validator;
    private final OrgScopeGuard orgScopeGuard;
    private final DomainSwitches switches;

    /** 未接入灰度开关时的兼容构造：等价于"全部域 ON"，保持既有行为不变。 */
    public PortalMetricsService(MetricsSource source, PortalQueryValidator validator, OrgScopeGuard orgScopeGuard) {
        this(source, validator, orgScopeGuard, DomainSwitches.allOn());
    }

    public PortalMetricsService(MetricsSource source, PortalQueryValidator validator,
                                OrgScopeGuard orgScopeGuard, DomainSwitches switches) {
        this.source = source;
        this.validator = validator;
        this.orgScopeGuard = orgScopeGuard;
        this.switches = switches == null ? DomainSwitches.allOff() : switches;
    }

    public Map<String, Object> query(String metricId, MetricsQuery query, PortalQueryValidator.Kind kind,
                                     HttpServletRequest request) {
        validator.validate(query, kind);

        // 灰度开关在鉴权之前：域关闭时连"你有没有权限"都不该回答，
        // 否则 403/503 的差异会泄露"这个域存在但你没权限"。
        String domain = DomainSwitches.domainOf(metricId);
        if (!domain.isEmpty() && !switches.readable(domain)) {
            throw PortalException.unavailable("域 " + domain + " 未开放（灰度开关 off）：" + metricId);
        }

        PortalPrincipal principal = principal();
        if (!principal.hasScope(SCOPE_READ)) {
            throw new PortalException(PortalErrorCode.INVALID_ARGUMENT,
                    "当前账号缺少 scope " + SCOPE_READ);
        }
        Set<String> orgScopes = orgScopeGuard.intersect(principal, query.orgCodes());

        MetricsSnapshot snapshot = source.fetch(metricId, query, orgScopes);
        logDegrade(metricId, snapshot);
        return body(meta(request, snapshot), snapshot.data());
    }

    private static PortalPrincipal principal() {
        Authentication authentication = SecurityContextHolder.getContext().getAuthentication();
        if (authentication == null || !(authentication.getPrincipal() instanceof PortalPrincipal principal)) {
            // 走到这里说明路径没被 SecurityConfig 保护，是配置漏洞而不是用户问题
            throw new PortalException(PortalErrorCode.INTERNAL, "缺少调用者身份");
        }
        return principal;
    }

    private static PortalMeta meta(HttpServletRequest request, MetricsSnapshot snapshot) {
        String requestId = AuthErrorWriter.requestId(request);
        return new PortalMeta(
                requestId,
                snapshot.asOf(),
                snapshot.source(),
                snapshot.freshnessTier(),
                snapshot.dataCutoff(),
                snapshot.partial(),
                snapshot.stale(),
                snapshot.degradeLevel().degraded(),
                snapshot.quality());
    }

    /** Meta 字段平铺在响应顶层（契约是 {@code allOf: [Meta, {data}]}），不是嵌在 {@code meta} 里。 */
    static Map<String, Object> body(PortalMeta meta, Object data) {
        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("requestId", meta.requestId());
        body.put("asOf", meta.asOf());
        body.put("source", meta.source());
        body.put("freshnessTier", meta.freshnessTier());
        body.put("dataCutoff", meta.dataCutoff());
        body.put("isPartial", meta.isPartial());
        body.put("stale", meta.stale());
        body.put("degraded", meta.degraded());
        body.put("quality", meta.quality());
        body.put("data", data == null ? Map.of() : data);
        return body;
    }

    /** 供 Controller 记录"哪个指标用了哪档降级"，降级次数是运维最关心的一个数。 */
    static void logDegrade(String metricId, MetricsSnapshot snapshot) {
        if (snapshot.degradeLevel().degraded()) {
            log.warn("[Portal] 指标 {} 降级到 {}，source={} stale={}",
                    metricId, snapshot.degradeLevel(), snapshot.source(), snapshot.stale());
        }
    }
}

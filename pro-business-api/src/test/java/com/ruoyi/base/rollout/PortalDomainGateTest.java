package com.ruoyi.base.rollout;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.ruoyi.base.auth.OrgScopeGuard;
import com.ruoyi.base.auth.PortalPrincipal;
import com.ruoyi.base.portal.MetricsQuery;
import com.ruoyi.base.portal.MetricsSnapshot;
import com.ruoyi.base.portal.MetricsSource;
import com.ruoyi.base.portal.PortalErrorCode;
import com.ruoyi.base.portal.PortalException;
import com.ruoyi.base.portal.PortalMeta;
import com.ruoyi.base.portal.PortalMetricsService;
import com.ruoyi.base.portal.PortalQueryValidator;
import java.time.Instant;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.context.SecurityContextHolder;

/**
 * 域开关在 Portal 编排里的位置与语义。
 *
 * <p>三条：域关闭 → 503（不是 403、不是空数据）；域打开 → 正常取数；
 * 域关闭时<b>连鉴权都不做</b>——403 与 503 的差异本身会泄露"这个域存在"。
 */
class PortalDomainGateTest {

    private final MetricsSource source = (metricId, query, scopes) -> new MetricsSnapshot(
            Map.of("value", 1), Instant.parse("2026-12-12T00:00:00Z"), Instant.parse("2026-12-12T00:00:00Z"),
            "GOLD_DWS", "DAILY", false, false, MetricsSnapshot.DegradeLevel.L0,
            new PortalMeta.Quality("OK", 0, false, "v1.0.0"));

    private final PortalQueryValidator validator = new PortalQueryValidator(366);
    private final OrgScopeGuard guard = new OrgScopeGuard();

    private static final MetricsQuery QUERY = new MetricsQuery(
            "2026-12-11T00:00:00Z", "2026-12-12T00:00:00Z", "DAY", null, null, null, null, null,
            null, null, null, null, null, null, null, null, null, null, null, null, null, null);

    private final MockHttpServletRequest request = new MockHttpServletRequest("POST", "/api/v1/portal/metrics/toll/summary");

    private PortalMetricsService service(DomainSwitches switches) {
        return new PortalMetricsService(source, validator, guard, switches);
    }

    private void principal(Set<String> orgs) {
        PortalPrincipal p = new PortalPrincipal("u1", "t1", orgs, Set.of("lake:read"), "j1",
                Instant.now(), Instant.now().plusSeconds(300));
        SecurityContextHolder.getContext().setAuthentication(
                new UsernamePasswordAuthenticationToken(p, null, java.util.List.of()));
    }

    @AfterEach
    void clear() {
        SecurityContextHolder.clearContext();
    }

    @Test
    @DisplayName("域 OFF：503 DATA_UNAVAILABLE，即使身份齐全")
    void offYields503() {
        principal(Set.of("*"));
        DomainSwitches switches = DomainSwitches.allOff();

        assertThatThrownBy(() -> service(switches).query("toll.summary", QUERY,
                PortalQueryValidator.Kind.TOLL, request))
                .isInstanceOf(PortalException.class)
                .extracting(ex -> ((PortalException) ex).code())
                .isEqualTo(PortalErrorCode.DATA_UNAVAILABLE);
    }

    @Test
    @DisplayName("域 OFF 且没有身份：仍然是 503，不暴露 401/403")
    void offBeforeAuthentication() {
        DomainSwitches switches = DomainSwitches.allOff();
        assertThatThrownBy(() -> service(switches).query("toll.summary", QUERY,
                PortalQueryValidator.Kind.TOLL, request))
                .isInstanceOf(PortalException.class)
                .extracting(ex -> ((PortalException) ex).code())
                .isEqualTo(PortalErrorCode.DATA_UNAVAILABLE);
    }

    @Test
    @DisplayName("域 SHADOW/ON：放行到取数")
    void shadowAndOnPassThrough() {
        principal(Set.of("*"));
        for (DomainSwitches switches : new DomainSwitches[]{
                switchesWith("toll", DomainSwitches.Mode.SHADOW),
                switchesWith("toll", DomainSwitches.Mode.ON)}) {
            Map<String, Object> body = service(switches).query("toll.summary", QUERY,
                    PortalQueryValidator.Kind.TOLL, request);
            assertThat(body).containsKey("data");
        }
    }

    @Test
    @DisplayName("只关一个域不影响其他域")
    void otherDomainsUnaffected() {
        principal(Set.of("*"));
        DomainSwitches switches = switchesWith("toll", DomainSwitches.Mode.OFF);

        assertThatThrownBy(() -> service(switches).query("toll.summary", QUERY,
                PortalQueryValidator.Kind.TOLL, request))
                .isInstanceOf(PortalException.class);
        assertThat(service(switches).query("highway.overview", QUERY,
                PortalQueryValidator.Kind.METRICS, request)).containsKey("data");
    }

    /** 只改一个域、其余保持 ON：验证"关一个不影响其他"需要先让其他域是开的。 */
    private static DomainSwitches switchesWith(String domain, DomainSwitches.Mode mode) {
        MockEnvironmentHolder env = new MockEnvironmentHolder();
        for (String d : DomainSwitches.DOMAINS) {
            env.set("traffic.rollout." + d, d.equals(domain) ? mode.name() : "on");
        }
        return DomainSwitches.from(env.environment());
    }

    /** 只为构造 Environment，避免测试里引入整个 Spring 容器。 */
    private static final class MockEnvironmentHolder {
        private final org.springframework.mock.env.MockEnvironment env =
                new org.springframework.mock.env.MockEnvironment();

        void set(String key, String value) {
            env.setProperty(key, value);
        }

        org.springframework.core.env.Environment environment() {
            return env;
        }
    }
}

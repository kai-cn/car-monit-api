package com.ruoyi.base.portal;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import com.ruoyi.base.auth.AuthConfig;
import com.ruoyi.base.auth.AuthExceptionHandler;
import com.ruoyi.base.auth.JwtVerifier;
import com.ruoyi.base.auth.JwksProvider;
import com.ruoyi.base.auth.OrgScopeGuard;
import com.ruoyi.base.auth.PortalPrincipal;
import com.ruoyi.base.auth.Rs256JwtVerifier;
import com.ruoyi.base.auth.SecurityConfig;
import com.ruoyi.base.auth.StaticJwksProvider;
import com.ruoyi.base.auth.TestJwt;
import java.security.KeyPair;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.security.web.FilterChainProxy;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.junit.jupiter.web.SpringJUnitWebConfig;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.web.context.WebApplicationContext;
import org.springframework.web.servlet.config.annotation.EnableWebMvc;

/**
 * Portal 端点的契约行为：鉴权、校验、降级、错误码。
 *
 * <p>数据源是桩，这里验的不是"数字对不对"（那要靠双跑），而是
 * <b>"数字之外的东西"对不对</b>：有没有 asOf、越界是不是 403、没数据是不是 503 而不是 0。
 */
@SpringJUnitWebConfig(classes = {SecurityConfig.class, AuthConfig.class, PortalMetricsTest.TestBeans.class})
@TestPropertySource(properties = {
        "traffic.auth.enabled=true",
        "traffic.auth.protected-paths=/base/**,/api/v1/portal/**",
        "traffic.portal.max-window-days=366"
})
class PortalMetricsTest {

    private static final String KID = "bff-test";
    private static final KeyPair PAIR = TestJwt.keyPair();
    private static final String VALID_BODY =
            "{\"startTime\":\"2026-12-10T00:00:00Z\",\"endTime\":\"2026-12-11T00:00:00Z\",\"grain\":\"DAY\"}";

    @Autowired
    private WebApplicationContext context;

    @Autowired
    private FilterChainProxy springSecurityFilterChain;

    @Autowired
    private SwitchableSource source;

    private MockMvc mvc;

    @BeforeEach
    void setUp() {
        mvc = MockMvcBuilders.webAppContextSetup(context)
                .addFilters(springSecurityFilterChain)
                .build();
        source.delegate = new StubSource();
    }

    private static String token(List<String> orgScopes) {
        return "Bearer " + TestJwt.token(PAIR, KID).claim("orgScopes", orgScopes).sign();
    }

    @Test
    @DisplayName("十个端点都可用，且都带齐 Meta")
    void allEndpointsRespondWithMeta() throws Exception {
        String body = "{\"startTime\":\"2026-12-10T00:00:00Z\",\"endTime\":\"2026-12-11T00:00:00Z\","
                + "\"grain\":\"DAY\",\"rankType\":\"GANTRY\","
                + "\"vehicleRef\":{\"scheme\":\"LEGACY_PLATE\",\"value\":\"赣B21E85\"}}";

        for (PortalEndpoint endpoint : PortalEndpoint.values()) {
            mvc.perform(post(endpoint.path())
                            .header("Authorization", token(List.of("ORG-3601")))
                            .contentType("application/json")
                            .content(body))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.asOf").exists())
                    .andExpect(jsonPath("$.source").value("GOLD_DWS"))
                    .andExpect(jsonPath("$.freshnessTier").exists())
                    .andExpect(jsonPath("$.dataCutoff").exists())
                    .andExpect(jsonPath("$.isPartial").value(false))
                    .andExpect(jsonPath("$.stale").value(false))
                    .andExpect(jsonPath("$.degraded").value(false))
                    .andExpect(jsonPath("$.quality.metricVersion").exists())
                    .andExpect(jsonPath("$.data").exists());
        }
    }

    @Test
    @DisplayName("没有令牌 → 401，不是 403（前端据此决定刷新 token 还是找管理员）")
    void requiresToken() throws Exception {
        mvc.perform(post("/api/v1/portal/metrics/traffic/flow")
                        .contentType("application/json").content(VALID_BODY))
                .andExpect(status().isUnauthorized())
                .andExpect(jsonPath("$.code").value("UNAUTHENTICATED"));
    }

    @Test
    @DisplayName("缺 grain → 400 且指出字段")
    void missingGrainIsInvalidArgument() throws Exception {
        mvc.perform(post("/api/v1/portal/metrics/traffic/flow")
                        .header("Authorization", token(List.of("ORG-3601")))
                        .contentType("application/json")
                        .content("{\"startTime\":\"2026-12-10T00:00:00Z\",\"endTime\":\"2026-12-11T00:00:00Z\"}"))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.code").value("INVALID_ARGUMENT"))
                .andExpect(jsonPath("$.details.field").value("grain"));
    }

    @Test
    @DisplayName("endTime 不晚于 startTime → 400")
    void reversedWindowIsInvalid() throws Exception {
        mvc.perform(post("/api/v1/portal/metrics/traffic/flow")
                        .header("Authorization", token(List.of("ORG-3601")))
                        .contentType("application/json")
                        .content("{\"startTime\":\"2026-12-11T00:00:00Z\",\"endTime\":\"2026-12-10T00:00:00Z\","
                                + "\"grain\":\"DAY\"}"))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.details.field").value("endTime"));
    }

    @Test
    @DisplayName("时间窗超上限 → 400，不静默截断（截断后的数字看起来完全正常）")
    void windowTooLargeIsRejected() throws Exception {
        mvc.perform(post("/api/v1/portal/metrics/traffic/flow")
                        .header("Authorization", token(List.of("ORG-3601")))
                        .contentType("application/json")
                        .content("{\"startTime\":\"2024-01-01T00:00:00Z\",\"endTime\":\"2026-12-11T00:00:00Z\","
                                + "\"grain\":\"DAY\"}"))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.message").value(org.hamcrest.Matchers.containsString("366")));
    }

    @Test
    @DisplayName("orgCodes 越界 → 403")
    void outOfScopeOrgIsForbidden() throws Exception {
        mvc.perform(post("/api/v1/portal/metrics/traffic/flow")
                        .header("Authorization", token(List.of("ORG-3601")))
                        .contentType("application/json")
                        .content("{\"startTime\":\"2026-12-10T00:00:00Z\",\"endTime\":\"2026-12-11T00:00:00Z\","
                                + "\"grain\":\"DAY\",\"orgCodes\":[\"ORG-9999\"]}"))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("FORBIDDEN_SCOPE"))
                .andExpect(jsonPath("$.details.orgCode").value("ORG-9999"));
    }

    @Test
    @DisplayName("数据源不可用 → 503 且响应里没有 data（不能把失败伪装成 0）")
    void unavailableSourceIsServiceUnavailable() throws Exception {
        source.delegate = new UnavailableMetricsSource("Gold 未接入");

        mvc.perform(post("/api/v1/portal/metrics/traffic/flow")
                        .header("Authorization", token(List.of("ORG-3601")))
                        .contentType("application/json").content(VALID_BODY))
                .andExpect(status().isServiceUnavailable())
                .andExpect(jsonPath("$.code").value("DATA_UNAVAILABLE"))
                .andExpect(jsonPath("$.retryable").value(true))
                .andExpect(jsonPath("$.data").doesNotExist())
                .andExpect(jsonPath("$.asOf").doesNotExist());
    }

    @Test
    @DisplayName("降级时 degraded=true 且仍带 asOf")
    void degradedStillHasAsOf() throws Exception {
        source.delegate = (metricId, query, orgScopes) -> new MetricsSnapshot(
                Map.of("series", List.of()), Instant.parse("2026-12-11T00:05:00Z"),
                Instant.parse("2026-12-11T00:00:00Z"), "ONLINE_DB", "FIVE_MIN", true, true,
                MetricsSnapshot.DegradeLevel.L2,
                new PortalMeta.Quality("DEGRADED", 3, false, "v1.0.0"));

        mvc.perform(post("/api/v1/portal/metrics/traffic/flow")
                        .header("Authorization", token(List.of("ORG-3601")))
                        .contentType("application/json").content(VALID_BODY))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.degraded").value(true))
                .andExpect(jsonPath("$.source").value("ONLINE_DB"))
                .andExpect(jsonPath("$.stale").value(true))
                .andExpect(jsonPath("$.isPartial").value(true))
                .andExpect(jsonPath("$.asOf").value("2026-12-11T00:05:00Z"))
                .andExpect(jsonPath("$.quality.lateEventCount").value(3));
    }

    @Test
    @DisplayName("轨迹缺 vehicleRef → 400")
    void trajectoryRequiresVehicleRef() throws Exception {
        mvc.perform(post("/api/v1/portal/vehicles/trajectory")
                        .header("Authorization", token(List.of("ORG-3601")))
                        .contentType("application/json")
                        .content("{\"startTime\":\"2026-12-09T00:00:00Z\",\"endTime\":\"2026-12-11T00:00:00Z\"}"))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.details.field").value("vehicleRef"));
    }

    @Test
    @DisplayName("vehicleRef.scheme 不是 LEGACY_PLATE → INVALID_VEHICLE_REF")
    void trajectoryRejectsUnknownScheme() throws Exception {
        mvc.perform(post("/api/v1/portal/vehicles/trajectory")
                        .header("Authorization", token(List.of("ORG-3601")))
                        .contentType("application/json")
                        .content("{\"startTime\":\"2026-12-09T00:00:00Z\",\"endTime\":\"2026-12-11T00:00:00Z\","
                                + "\"vehicleRef\":{\"scheme\":\"PLATE_TOKEN\",\"value\":\"abc\"}}"))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.code").value("INVALID_VEHICLE_REF"));
    }

    @Test
    @DisplayName("未知 Portal 路径 → 404 NOT_FOUND")
    void unknownPathIsNotFound() throws Exception {
        mvc.perform(post("/api/v1/portal/metrics/nope")
                        .header("Authorization", token(List.of("ORG-3601")))
                        .contentType("application/json").content(VALID_BODY))
                .andExpect(status().isNotFound())
                .andExpect(jsonPath("$.code").value("NOT_FOUND"));
    }

    @Test
    @DisplayName("orgCodes 不传 → 用令牌全量范围，且数据源收到的是求交后的范围")
    void orgScopesPassedToSource() throws Exception {
        StubSource stub = new StubSource();
        source.delegate = stub;

        mvc.perform(post("/api/v1/portal/metrics/traffic/flow")
                        .header("Authorization", token(List.of("ORG-3601", "ORG-3602")))
                        .contentType("application/json").content(VALID_BODY))
                .andExpect(status().isOk());

        assertThat(stub.lastOrgScopes).containsExactlyInAnyOrder("ORG-3601", "ORG-3602");
    }

    /** 可切换的数据源：让"正常/不可用"两条路径用同一个 Controller 跑。 */
    static class SwitchableSource implements MetricsSource {

        volatile MetricsSource delegate;

        @Override
        public MetricsSnapshot fetch(String metricId, MetricsQuery query, Set<String> orgScopes) {
            return delegate.fetch(metricId, query, orgScopes);
        }
    }

    static class StubSource implements MetricsSource {

        Set<String> lastOrgScopes;

        @Override
        public MetricsSnapshot fetch(String metricId, MetricsQuery query, Set<String> orgScopes) {
            lastOrgScopes = orgScopes;
            return new MetricsSnapshot(
                    Map.of("series", List.of()),
                    Instant.parse("2026-12-11T01:00:00Z"),
                    Instant.parse("2026-12-11T00:00:00Z"),
                    "GOLD_DWS", "HOURLY", false, false,
                    MetricsSnapshot.DegradeLevel.L0,
                    new PortalMeta.Quality("OK", 0, false, "v1.0.0"));
        }
    }

    @Configuration
    @EnableWebMvc
    static class TestBeans {

        @Bean
        JwksProvider jwksProvider() {
            return new StaticJwksProvider(KID, PAIR.getPublic());
        }

        @Bean
        JwtVerifier jwtVerifier(JwksProvider jwksProvider, com.ruoyi.base.auth.AuthProperties properties) {
            return new Rs256JwtVerifier(jwksProvider, properties);
        }

        @Bean
        OrgScopeGuard orgScopeGuard() {
            return new OrgScopeGuard();
        }

        @Bean
        PortalQueryValidator portalQueryValidator() {
            return new PortalQueryValidator(366);
        }

        @Bean
        SwitchableSource metricsSource() {
            SwitchableSource switchable = new SwitchableSource();
            switchable.delegate = new StubSource();
            return switchable;
        }

        @Bean
        PortalMetricsService portalMetricsService(MetricsSource source,
                                                  PortalQueryValidator validator,
                                                  OrgScopeGuard guard) {
            return new PortalMetricsService(source, validator, guard);
        }

        @Bean
        PortalMetricsController portalMetricsController(PortalMetricsService service) {
            return new PortalMetricsController(service);
        }

        @Bean
        PortalExceptionHandler portalExceptionHandler() {
            return new PortalExceptionHandler();
        }

        @Bean
        AuthExceptionHandler authExceptionHandler() {
            return new AuthExceptionHandler();
        }
    }
}

package com.ruoyi.base.auth;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import java.security.KeyPair;
import java.time.Instant;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.web.FilterChainProxy;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.junit.jupiter.web.SpringJUnitWebConfig;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.context.WebApplicationContext;
import org.springframework.web.servlet.config.annotation.EnableWebMvc;

/**
 * 八类越权的 HTTP 级门禁。
 *
 * <p>用最小上下文（只装 SecurityConfig + 一个探针 Controller）而不是整机上下文：
 * 这里要验的是<b>过滤器链与路径规则</b>，拉起整个应用只会把 Kafka、ES、数据源
 * 一起拽进来，跑得慢还容易因为环境问题变红。
 */
@SpringJUnitWebConfig(classes = {SecurityConfig.class, AuthConfig.class, PortalAuthzTest.ProbeConfig.class})
@TestPropertySource(properties = {
        "traffic.auth.enabled=true",
        "traffic.auth.protected-paths=/base/**,/api/v1/portal/**"
})
class PortalAuthzTest {

    private static final String KID = "bff-test";
    private static final KeyPair PAIR = TestJwt.keyPair();

    @Autowired
    private WebApplicationContext context;

    @Autowired
    private FilterChainProxy springSecurityFilterChain;

    private MockMvc mvc;

    @BeforeEach
    void setUp() {
        mvc = MockMvcBuilders.webAppContextSetup(context)
                .addFilters(springSecurityFilterChain)
                .build();
        SecurityContextHolder.clearContext();
    }

    private static String bearer(String token) {
        return "Bearer " + token;
    }

    private static String validToken() {
        return TestJwt.token(PAIR, KID).sign();
    }

    @Test
    @DisplayName("无 token 访问 /api/v1/portal/** → 401")
    void portalRequiresToken() throws Exception {
        mvc.perform(get("/api/v1/portal/ping"))
                .andExpect(status().isUnauthorized())
                .andExpect(jsonPath("$.code").value("UNAUTHENTICATED"))
                .andExpect(jsonPath("$.retryable").value(false))
                .andExpect(jsonPath("$.requestId").isNotEmpty())
                .andExpect(jsonPath("$.details").exists());
    }

    @Test
    @DisplayName("无 token 访问 /base/** → 401")
    void baseRequiresToken() throws Exception {
        mvc.perform(get("/base/ping")).andExpect(status().isUnauthorized());
    }

    @Test
    @DisplayName("过期 token → 401")
    void expiredToken() throws Exception {
        String token = TestJwt.token(PAIR, KID)
                .claim("iat", Instant.now().minusSeconds(900).getEpochSecond())
                .claim("exp", Instant.now().minusSeconds(120).getEpochSecond())
                .sign();

        mvc.perform(get("/api/v1/portal/ping").header("Authorization", bearer(token)))
                .andExpect(status().isUnauthorized());
    }

    @Test
    @DisplayName("有效 token → 200")
    void validTokenPasses() throws Exception {
        mvc.perform(get("/api/v1/portal/ping").header("Authorization", bearer(validToken())))
                .andExpect(status().isOk());
        mvc.perform(get("/base/ping").header("Authorization", bearer(validToken())))
                .andExpect(status().isOk());
    }

    @Test
    @DisplayName("只带 X-Internal-Token → 401（共享令牌不是用户身份）")
    void internalTokenIsNotIdentity() throws Exception {
        mvc.perform(get("/base/ping").header("X-Internal-Token", "s3cret-ops-token"))
                .andExpect(status().isUnauthorized());
        mvc.perform(get("/api/v1/portal/ping").header("X-Internal-Token", "s3cret-ops-token"))
                .andExpect(status().isUnauthorized());
    }

    @Test
    @DisplayName("内部端点语义不变：/api/v3/** 不因本次改造被要求 JWT")
    void internalEndpointsUntouched() throws Exception {
        mvc.perform(get("/api/v3/ping")).andExpect(status().isOk());
    }

    @Test
    @DisplayName("orgScopes=[] → 403 FORBIDDEN_SCOPE")
    void emptyScopesForbidden() throws Exception {
        String token = TestJwt.token(PAIR, KID).claim("orgScopes", List.of()).sign();

        mvc.perform(get("/api/v1/portal/scope").header("Authorization", bearer(token)))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("FORBIDDEN_SCOPE"));
    }

    @Test
    @DisplayName("orgCode 越界 → 403 且 details 指出越界机构")
    void outOfScopeOrgForbidden() throws Exception {
        mvc.perform(get("/api/v1/portal/scope").param("orgCode", "ORG-9999")
                        .header("Authorization", bearer(validToken())))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("FORBIDDEN_SCOPE"))
                .andExpect(jsonPath("$.details.orgCode").value("ORG-9999"));
    }

    @Test
    @DisplayName("范围内的 orgCode → 200")
    void inScopeOrgPasses() throws Exception {
        MvcResult result = mvc.perform(get("/api/v1/portal/scope").param("orgCode", "ORG-3601")
                        .header("Authorization", bearer(validToken())))
                .andExpect(status().isOk())
                .andReturn();

        assertThat(result.getResponse().getContentAsString()).contains("ORG-3601");
    }

    @Configuration
    @EnableWebMvc
    static class ProbeConfig {

        @Bean
        JwksProvider jwksProvider() {
            return new StaticJwksProvider(KID, PAIR.getPublic());
        }

        @Bean
        JwtVerifier jwtVerifier(JwksProvider jwksProvider, AuthProperties properties) {
            return new Rs256JwtVerifier(jwksProvider, properties);
        }

        @Bean
        OrgScopeGuard orgScopeGuard() {
            return new OrgScopeGuard();
        }

        @Bean
        AuthExceptionHandler authExceptionHandler() {
            return new AuthExceptionHandler();
        }

        @Bean
        ProbeController probeController(OrgScopeGuard guard) {
            return new ProbeController(guard);
        }
    }

    /** 只用来证明"路径受不受保护"，不含业务。 */
    @RestController
    static class ProbeController {

        private final OrgScopeGuard guard;

        ProbeController(OrgScopeGuard guard) {
            this.guard = guard;
        }

        @GetMapping("/base/ping")
        String base() {
            return "ok";
        }

        @GetMapping("/api/v1/portal/ping")
        String portal() {
            return "ok";
        }

        @GetMapping("/api/v3/ping")
        String internal() {
            return "ok";
        }

        @GetMapping("/api/v1/portal/scope")
        String scope(@RequestParam(required = false) String orgCode) {
            PortalPrincipal principal = (PortalPrincipal) SecurityContextHolder.getContext()
                    .getAuthentication().getPrincipal();
            return String.valueOf(guard.check(principal, orgCode));
        }
    }
}

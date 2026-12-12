package com.ruoyi.base.v3.export.approval;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import com.ruoyi.base.auth.AuthProperties;
import com.ruoyi.base.auth.JwtVerifier;
import com.ruoyi.base.auth.Rs256JwtVerifier;
import com.ruoyi.base.auth.StaticJwksProvider;
import com.ruoyi.base.auth.TestJwt;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.http.HttpClient;
import java.nio.charset.StandardCharsets;
import java.security.KeyPair;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RestController;

/**
 * 导出审批的拒绝矩阵。
 *
 * <p>重点不是"有效审批能过"，而是<b>每种绕过路径都过不去</b>：
 * 共享令牌、用户令牌、过期审批、超长有效期、已撤销、已消费、上游挂了。
 * 少了任何一条，"导出含车牌的数据"就多一个不需要签字的入口。
 */
class ExportApprovalTest {

    private static final String KID = "bff-test";
    private static final KeyPair PAIR = TestJwt.keyPair();
    private static final String APPROVAL_ID = "AP-2026-0001";

    private HttpServer backend;
    private MockMvc mvc;
    private ApprovalProperties approvalProperties;

    /** 让每个用例自己决定 Backend 怎么回。 */
    private final AtomicReference<Responder> responder = new AtomicReference<Responder>();

    private interface Responder {
        void respond(HttpExchange exchange) throws IOException;
    }

    @BeforeEach
    void setUp() throws IOException {
        backend = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        backend.createContext("/api/backend/v1/approvals/", exchange -> {
            try {
                responder.get().respond(exchange);
            } catch (IOException e) {
                exchange.close();
            }
        });
        backend.start();

        AuthProperties authProperties = new AuthProperties();
        authProperties.setApprovalIntrospectionUrl(
                "http://127.0.0.1:" + backend.getAddress().getPort() + "/api/backend/v1/approvals");
        authProperties.setApprovalMaxTtl(Duration.ofSeconds(600));

        approvalProperties = new ApprovalProperties();
        approvalProperties.setTimeout(Duration.ofMillis(800));

        JwtVerifier verifier = new Rs256JwtVerifier(new StaticJwksProvider(KID, PAIR.getPublic()), authProperties);
        ApprovalIntrospector introspector = new HttpApprovalIntrospector(
                authProperties.getApprovalIntrospectionUrl(),
                approvalProperties.getTimeout(),
                HttpClient.newBuilder().connectTimeout(Duration.ofMillis(800)).build());

        ExportApprovalFilter filter = new ExportApprovalFilter(
                verifier, introspector, authProperties, approvalProperties);
        mvc = MockMvcBuilders.standaloneSetup(new ProbeController()).addFilter(filter).build();

        responder.set(exchange -> json(exchange, 200,
                "{\"approvalId\":\"" + APPROVAL_ID + "\",\"status\":\"APPROVED\","
                        + "\"orgScopes\":[\"ORG-3601\",\"ORG-3602\"],\"consumed\":false}"));
    }

    @AfterEach
    void tearDown() {
        backend.stop(0);
    }

    private static void json(HttpExchange exchange, int status, String body) throws IOException {
        byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
        exchange.getResponseHeaders().add("Content-Type", "application/json");
        exchange.sendResponseHeaders(status, bytes.length);
        exchange.getResponseBody().write(bytes);
        exchange.close();
    }

    private static String approvalToken(long ttlSeconds, List<String> scopes, List<String> orgs) {
        Instant now = Instant.now();
        return TestJwt.token(PAIR, KID)
                .claim("aud", Rs256JwtVerifier.APPROVAL_AUDIENCE)
                .claim("approvalId", APPROVAL_ID)
                .claim("scopes", scopes)
                .claim("orgScopes", orgs)
                .claim("iat", now.getEpochSecond())
                .claim("exp", now.plusSeconds(ttlSeconds).getEpochSecond())
                .sign();
    }

    private static String validApproval() {
        return approvalToken(600, List.of("lake:export"), List.of("ORG-3601"));
    }

    @Test
    @DisplayName("有效审批 → 200，且审批上下文传给下游")
    void validApprovalPasses() throws Exception {
        MvcResult result = mvc.perform(post("/api/v3/export/full")
                        .header("Authorization", "Bearer " + validApproval()))
                .andExpect(status().isOk())
                .andReturn();

        assertThat(result.getResponse().getContentAsString()).contains(APPROVAL_ID);
    }

    @Test
    @DisplayName("没有令牌 → 403 APPROVAL_INVALID")
    void missingTokenRejected() throws Exception {
        mvc.perform(post("/api/v3/export/full"))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("APPROVAL_INVALID"))
                .andExpect(jsonPath("$.retryable").value(false));
    }

    @Test
    @DisplayName("只带 X-Internal-Token → 403（共享令牌不能代表用户导出）")
    void internalTokenCannotExport() throws Exception {
        mvc.perform(post("/api/v3/export/full").header("X-Internal-Token", "ops-token"))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("APPROVAL_INVALID"))
                .andExpect(jsonPath("$.message").value(org.hamcrest.Matchers.containsString("X-Internal-Token")));
    }

    @Test
    @DisplayName("用户令牌冒充审批令牌 → 403（受众不同）")
    void userTokenCannotExport() throws Exception {
        String userToken = TestJwt.token(PAIR, KID).sign();

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + userToken))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("APPROVAL_INVALID"));
    }

    @Test
    @DisplayName("审批令牌过期 → 403")
    void expiredApprovalRejected() throws Exception {
        String token = approvalToken(-30, List.of("lake:export"), List.of("ORG-3601"));

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + token))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("APPROVAL_INVALID"));
    }

    @Test
    @DisplayName("审批令牌有效期超过 600s → 403")
    void approvalTtlTooLongRejected() throws Exception {
        String token = approvalToken(3600, List.of("lake:export"), List.of("ORG-3601"));

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + token))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("APPROVAL_INVALID"));
    }

    @Test
    @DisplayName("缺 lake:export scope → 403")
    void missingScopeRejected() throws Exception {
        String token = approvalToken(600, List.of("lake:read"), List.of("ORG-3601"));

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + token))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.message").value(org.hamcrest.Matchers.containsString("lake:export")));
    }

    @Test
    @DisplayName("审批单被撤销（REJECTED）→ 403")
    void rejectedApprovalRejected() throws Exception {
        responder.set(exchange -> json(exchange, 200,
                "{\"approvalId\":\"" + APPROVAL_ID + "\",\"status\":\"REJECTED\",\"orgScopes\":[],\"consumed\":false}"));

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + validApproval()))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.message").value(org.hamcrest.Matchers.containsString("REJECTED")));
    }

    @Test
    @DisplayName("审批单已消费 → 403")
    void consumedApprovalRejected() throws Exception {
        responder.set(exchange -> json(exchange, 200,
                "{\"approvalId\":\"" + APPROVAL_ID + "\",\"status\":\"APPROVED\","
                        + "\"orgScopes\":[\"ORG-3601\"],\"consumed\":true}"));

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + validApproval()))
                .andExpect(status().isForbidden());
    }

    @Test
    @DisplayName("审批单不存在（404）→ 403，不是 503")
    void unknownApprovalRejected() throws Exception {
        responder.set(exchange -> json(exchange, 404, "{\"message\":\"not found\"}"));

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + validApproval()))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("APPROVAL_INVALID"));
    }

    @Test
    @DisplayName("审批范围与令牌范围无交集 → 403")
    void disjointOrgScopesRejected() throws Exception {
        responder.set(exchange -> json(exchange, 200,
                "{\"approvalId\":\"" + APPROVAL_ID + "\",\"status\":\"APPROVED\","
                        + "\"orgScopes\":[\"ORG-8888\"],\"consumed\":false}"));
        String token = approvalToken(600, List.of("lake:export"), List.of("ORG-3601"));

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + token))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.message").value(org.hamcrest.Matchers.containsString("无交集")));
    }

    @Test
    @DisplayName("introspection 不可用 → 503（不得放行，也不得伪装成 403）")
    void introspectionDownIsUnavailable() throws Exception {
        backend.stop(0);

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + validApproval()))
                .andExpect(status().isServiceUnavailable())
                .andExpect(jsonPath("$.code").value("AUTHZ_UPSTREAM_UNAVAILABLE"))
                .andExpect(jsonPath("$.retryable").value(true));
    }

    @Test
    @DisplayName("introspection 返回 500 → 503")
    void introspectionErrorIsUnavailable() throws Exception {
        responder.set(exchange -> json(exchange, 500, "{\"message\":\"boom\"}"));

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + validApproval()))
                .andExpect(status().isServiceUnavailable());
    }

    @Test
    @DisplayName("审批单号被篡改（Backend 回的单号与请求不一致）→ 403")
    void mismatchedApprovalIdRejected() throws Exception {
        responder.set(exchange -> json(exchange, 200,
                "{\"approvalId\":\"AP-OTHER\",\"status\":\"APPROVED\","
                        + "\"orgScopes\":[\"ORG-3601\"],\"consumed\":false}"));

        mvc.perform(post("/api/v3/export/full").header("Authorization", "Bearer " + validApproval()))
                .andExpect(status().isForbidden());
    }

    @Test
    @DisplayName("下载路径同样需要审批")
    void downloadRequiresApproval() throws Exception {
        mvc.perform(get("/api/v1/large/export/download/t-1"))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("APPROVAL_INVALID"));

        mvc.perform(get("/api/v1/large/export/download/t-1")
                        .header("Authorization", "Bearer " + validApproval()))
                .andExpect(status().isOk());
    }

    @Test
    @DisplayName("注册只覆盖三个导出动作，健康检查不被审批挡住")
    void registrationCoversOnlyExportActions() {
        ExportApprovalConfig config = new ExportApprovalConfig();
        AuthProperties authProperties = new AuthProperties();
        JwtVerifier verifier = new Rs256JwtVerifier(new StaticJwksProvider(KID, PAIR.getPublic()), authProperties);

        var registration = config.exportApprovalFilterRegistration(verifier,
                approvalId -> new ApprovalState(approvalId, "APPROVED", java.util.Set.of("ORG-3601"), false),
                authProperties, new ApprovalProperties());

        assertThat(registration.getUrlPatterns()).containsExactlyInAnyOrder(
                "/api/v3/export/full", "/api/v3/export/display", "/api/v1/large/export/download/*");
    }

    @RestController
    static class ProbeController {

        @PostMapping("/api/v3/export/full")
        String create(jakarta.servlet.http.HttpServletRequest request) {
            Object id = request.getAttribute(ExportApprovalFilter.ATTR_APPROVAL_ID);
            Object orgs = request.getAttribute(ExportApprovalFilter.ATTR_APPROVAL_ORGS);
            return "created:" + id + ":" + orgs;
        }

        @GetMapping("/api/v1/large/export/download/{taskId}")
        String download() {
            return "file";
        }
    }
}

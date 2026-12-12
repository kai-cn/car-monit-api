package com.ruoyi.base.auth;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.http.HttpClient;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

/**
 * UUM 客户端：缓存与熔断是两件事。
 *
 * <p>核心用例是 {@link #cachedButUpstreamDownStillFails()}——缓存热着、UUM 已经挂了，
 * 必须 503 而不是把缓存里的身份再拿出来用。这条不成立，吊销账号就能继续查数据，
 * 而且没有任何日志会显示异常。
 */
class UumClientTest {

    private HttpServer server;
    private AuthProperties properties;
    private HttpUumClient client;
    private final AtomicInteger hits = new AtomicInteger();

    @BeforeEach
    void setUp() throws IOException {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/uum/verify", this::verify);
        server.start();

        properties = new AuthProperties();
        properties.setUumUrl("http://127.0.0.1:" + server.getAddress().getPort() + "/uum/verify");
        properties.setUumTimeout(Duration.ofMillis(800));
        properties.setUumCacheTtl(Duration.ofMinutes(5));
        client = new HttpUumClient(properties, HttpClient.newBuilder()
                .connectTimeout(Duration.ofMillis(800)).build());
    }

    @AfterEach
    void tearDown() {
        server.stop(0);
    }

    private void verify(HttpExchange exchange) throws IOException {
        hits.incrementAndGet();
        String body = new String(exchange.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
        if (body.contains("\"bad\"")) {
            respond(exchange, 401, "{\"message\":\"invalid token\"}");
            return;
        }
        respond(exchange, 200, "{\"sub\":\"u-1001\",\"tenantId\":\"t-360000\","
                + "\"orgScopes\":[\"ORG-3601\",\"ORG-3602\"],\"scopes\":[\"lake:read\"]}");
    }

    private static void respond(HttpExchange exchange, int status, String body) throws IOException {
        byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
        exchange.getResponseHeaders().add("Content-Type", "application/json");
        exchange.sendResponseHeaders(status, bytes.length);
        exchange.getResponseBody().write(bytes);
        exchange.close();
    }

    @Test
    @DisplayName("正常：opaque token 换到全量 org scopes")
    void resolve() {
        UumIdentity identity = client.resolve("opaque-ok");

        assertThat(identity.subject()).isEqualTo("u-1001");
        assertThat(identity.orgScopes()).containsExactlyInAnyOrder("ORG-3601", "ORG-3602");
        assertThat(identity.scopes()).containsExactly("lake:read");
    }

    @Test
    @DisplayName("缓存命中不再打 UUM")
    void cacheHit() {
        client.resolve("opaque-ok");
        client.resolve("opaque-ok");

        assertThat(hits.get()).isEqualTo(1);
    }

    @Test
    @DisplayName("token 无效 → 401，且不能把 UUM 判成故障")
    void invalidTokenIsNotOutage() {
        assertThatThrownBy(() -> client.resolve("bad"))
                .isInstanceOf(AuthException.class)
                .extracting(e -> ((AuthException) e).code())
                .isEqualTo(AuthErrorCode.UNAUTHENTICATED);
        assertThat(client.isUpstreamDown()).as("401 是用户的问题，不是上游故障").isFalse();
    }

    @Test
    @DisplayName("UUM 挂掉 → 503 且置熔断")
    void upstreamDown() {
        server.stop(0);

        assertThatThrownBy(() -> client.resolve("opaque-ok"))
                .isInstanceOf(AuthException.class)
                .extracting(e -> ((AuthException) e).code())
                .isEqualTo(AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE);
        assertThat(client.isUpstreamDown()).isTrue();
    }

    @Test
    @DisplayName("缓存还热着、UUM 已挂：仍然 503（探针的意义）")
    void cachedButUpstreamDownStillFails() {
        // 1) 先让缓存热起来
        assertThat(client.resolve("opaque-ok").subject()).isEqualTo("u-1001");

        // 2) UUM 挂掉，探针发现
        server.stop(0);
        assertThat(client.probe()).isFalse();
        assertThat(client.isUpstreamDown()).isTrue();

        // 3) 同一个 token 再来：缓存是新鲜的，但绝不能放行
        assertThatThrownBy(() -> client.resolve("opaque-ok"))
                .isInstanceOf(AuthException.class)
                .extracting(e -> ((AuthException) e).code())
                .isEqualTo(AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE);
    }

    @Test
    @DisplayName("未配置 uum-url → 503，不是放行")
    void missingUrl() {
        properties.setUumUrl("");
        HttpUumClient bare = new HttpUumClient(properties, HttpClient.newHttpClient());

        assertThatThrownBy(() -> bare.resolve("opaque-ok"))
                .isInstanceOf(AuthException.class)
                .extracting(e -> ((AuthException) e).code())
                .isEqualTo(AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE);
    }
}

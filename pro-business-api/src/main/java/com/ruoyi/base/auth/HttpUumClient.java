package com.ruoyi.base.auth;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Component;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 用 JDK HttpClient 调 UUM 校验 opaque token。
 *
 * <p><b>缓存与熔断是两件事，不能混</b>：
 * <ul>
 *   <li>缓存（{@code uum-cache-ttl}）只为降延迟；</li>
 *   <li>熔断标志只为"UUM 挂了就别再放人进来"。</li>
 * </ul>
 * 只有缓存、没有探针，就会出现最坏的情况：UUM 已经挂了 10 分钟，缓存还没过期，
 * 这 10 分钟里所有请求照常放行——吊销的账号也能继续查。所以
 * {@link UumHealthProbe} 会独立探活，探活失败即置 {@code upstreamDown}，
 * 此后<b>无论缓存是否新鲜一律 503</b>。
 *
 * <p>缓存键用 token 的 SHA-256，不存原文：堆转储里出现一堆有效 token 是事故，
 * 出现一堆哈希不是。
 */
@Component
public class HttpUumClient implements UumClient {

    private static final Logger log = LoggerFactory.getLogger(HttpUumClient.class);
    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final AuthProperties properties;
    private final HttpClient http;
    private final Map<String, Cached> cache = new ConcurrentHashMap<String, Cached>();

    /** UUM 是否已知不可用。volatile：读多写少，且必须是立即可见的。 */
    private volatile boolean upstreamDown;

    @Autowired
    public HttpUumClient(AuthProperties properties) {
        this(properties, HttpClient.newBuilder()
                .connectTimeout(properties.getUumTimeout())
                .build());
    }

    HttpUumClient(AuthProperties properties, HttpClient http) {
        this.properties = properties;
        this.http = http;
    }

    @Override
    public UumIdentity resolve(String opaqueToken) {
        if (opaqueToken == null || opaqueToken.isBlank()) {
            throw AuthException.unauthenticated("缺少 UUM token");
        }
        if (upstreamDown) {
            // 关键：不看缓存。UUM 不可用时放行的每一个请求都可能是已吊销的账号
            throw new AuthException(AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE,
                    "UUM 不可用，身份校验暂停");
        }
        String key = hash(opaqueToken);
        Cached cached = cache.get(key);
        if (cached != null && Duration.between(cached.fetchedAt(), Instant.now())
                .compareTo(properties.getUumCacheTtl()) < 0) {
            return cached.identity();
        }
        UumIdentity identity = fetch(opaqueToken);
        cache.put(key, new Cached(identity, Instant.now()));
        return identity;
    }

    /** 探活：能拿到 HTTP 响应就算活着（401/405 也说明服务在）。 */
    public boolean probe() {
        String url = properties.getUumUrl();
        if (url == null || url.isBlank()) {
            return true;
        }
        try {
            HttpRequest request = HttpRequest.newBuilder(URI.create(url))
                    .timeout(properties.getUumTimeout())
                    .GET()
                    .build();
            http.send(request, HttpResponse.BodyHandlers.discarding());
            markUp();
            return true;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            markDown("探活被中断");
            return false;
        } catch (Exception e) {
            markDown("探活失败: " + e.getMessage());
            return false;
        }
    }

    public boolean isUpstreamDown() {
        return upstreamDown;
    }

    private UumIdentity fetch(String opaqueToken) {
        String url = properties.getUumUrl();
        if (url == null || url.isBlank()) {
            throw new AuthException(AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE, "未配置 traffic.auth.uum-url");
        }
        try {
            String body = MAPPER.writeValueAsString(Map.of("token", opaqueToken));
            HttpRequest request = HttpRequest.newBuilder(URI.create(url))
                    .timeout(properties.getUumTimeout())
                    .header("Content-Type", "application/json")
                    .POST(HttpRequest.BodyPublishers.ofString(body, StandardCharsets.UTF_8))
                    .build();
            HttpResponse<String> response = http.send(request, HttpResponse.BodyHandlers.ofString());
            int status = response.statusCode();
            if (status == 401 || status == 403) {
                // token 无效是用户的问题，不是上游故障：401，且不能把 UUM 标成 down
                throw AuthException.unauthenticated("UUM token 无效");
            }
            if (status != 200) {
                markDown("UUM 返回 " + status);
                throw new AuthException(AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE, "UUM 返回 " + status);
            }
            markUp();
            return parse(response.body());
        } catch (AuthException e) {
            throw e;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            markDown("调用 UUM 被中断");
            throw AuthException.upstream("调用 UUM 被中断", e);
        } catch (Exception e) {
            markDown("调用 UUM 失败: " + e.getMessage());
            throw AuthException.upstream("调用 UUM 失败: " + e.getMessage(), e);
        }
    }

    static UumIdentity parse(String body) {
        JsonNode root = MAPPER.readTree(body);
        String subject = text(root, "sub");
        if (subject == null || subject.isBlank()) {
            // 200 但没有主体：这比 500 更危险，说明上游语义变了，宁可拒绝
            markUnusable("UUM 响应缺少 sub");
        }
        return new UumIdentity(subject, text(root, "tenantId"),
                stringSet(root, "orgScopes"), stringSet(root, "scopes"));
    }

    private static void markUnusable(String message) {
        throw new AuthException(AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE, message);
    }

    private void markUp() {
        if (upstreamDown) {
            log.warn("[鉴权] UUM 恢复");
            upstreamDown = false;
        }
    }

    private void markDown(String reason) {
        if (!upstreamDown) {
            log.error("[鉴权] UUM 不可用，鉴权转入 503：{}", reason);
        }
        upstreamDown = true;
    }

    private static String text(JsonNode node, String field) {
        JsonNode value = node.get(field);
        return value == null || value.isNull() ? null : value.asText();
    }

    private static Set<String> stringSet(JsonNode node, String field) {
        JsonNode value = node.get(field);
        if (value == null || !value.isArray()) {
            return Set.of();
        }
        Set<String> out = new LinkedHashSet<String>();
        for (JsonNode item : value) {
            out.add(item.asText());
        }
        return out;
    }

    private static String hash(String token) {
        try {
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(token.getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder(digest.length * 2);
            for (byte b : digest) {
                sb.append(Character.forDigit((b >> 4) & 0xF, 16)).append(Character.forDigit(b & 0xF, 16));
            }
            return sb.toString();
        } catch (Exception e) {
            throw new IllegalStateException("SHA-256 不可用", e);
        }
    }

    private record Cached(UumIdentity identity, Instant fetchedAt) {
    }
}

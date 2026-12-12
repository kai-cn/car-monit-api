package com.ruoyi.base.auth;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Component;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

import java.math.BigInteger;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.security.KeyFactory;
import java.security.PublicKey;
import java.security.spec.RSAPublicKeySpec;
import java.time.Duration;
import java.time.Instant;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 从 BFF 的 {@code /jwks} 拉公钥，进程内缓存。
 *
 * <p>缓存过期后拉取失败<b>直接 503</b>，不拿过期 key 硬撑：key 轮换期间旧 key 已被吊销，
 * 用它验签等于接受一批本该失效的 token。
 */
@Component
public class HttpJwksProvider implements JwksProvider {

    private static final Logger log = LoggerFactory.getLogger(HttpJwksProvider.class);
    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final AuthProperties properties;
    private final HttpClient http;

    private volatile Map<String, PublicKey> cache = Map.of();
    private volatile Instant fetchedAt = Instant.EPOCH;

    @Autowired
    public HttpJwksProvider(AuthProperties properties) {
        this(properties, HttpClient.newBuilder()
                .connectTimeout(properties.getJwksTimeout())
                .build());
    }

    HttpJwksProvider(AuthProperties properties, HttpClient http) {
        this.properties = properties;
        this.http = http;
    }

    @Override
    public PublicKey key(String kid) {
        Map<String, PublicKey> keys = keys();
        PublicKey key = kid == null || kid.isBlank() ? single(keys) : keys.get(kid);
        if (key == null) {
            // kid 对不上可能是轮换瞬间的窗口，也可能是伪造；两者都只能拒
            throw AuthException.unauthenticated("未知的签名密钥 kid=" + kid);
        }
        return key;
    }

    private static PublicKey single(Map<String, PublicKey> keys) {
        if (keys.size() == 1) {
            return keys.values().iterator().next();
        }
        throw AuthException.unauthenticated("令牌缺少 kid，且 JWKS 中有多个密钥");
    }

    private Map<String, PublicKey> keys() {
        Instant now = Instant.now();
        if (!cache.isEmpty() && Duration.between(fetchedAt, now).compareTo(properties.getJwksCacheTtl()) < 0) {
            return cache;
        }
        synchronized (this) {
            if (!cache.isEmpty()
                    && Duration.between(fetchedAt, Instant.now()).compareTo(properties.getJwksCacheTtl()) < 0) {
                return cache;
            }
            Map<String, PublicKey> fresh = fetch();
            cache = fresh;
            fetchedAt = Instant.now();
            return fresh;
        }
    }

    private Map<String, PublicKey> fetch() {
        String url = properties.getJwksUrl();
        if (url == null || url.isBlank()) {
            // 没配 JWKS 就验不了签，验不了签就不能放行 —— 这是 401 不是 503
            throw AuthException.unauthenticated("未配置 traffic.auth.jwks-url，无法验签");
        }
        try {
            HttpRequest request = HttpRequest.newBuilder(URI.create(url))
                    .timeout(properties.getJwksTimeout())
                    .header("Accept", "application/json")
                    .GET()
                    .build();
            HttpResponse<String> response = http.send(request, HttpResponse.BodyHandlers.ofString());
            if (response.statusCode() != 200) {
                throw AuthException.upstream("JWKS 返回 " + response.statusCode(), null);
            }
            return parse(response.body());
        } catch (AuthException e) {
            throw e;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw AuthException.upstream("拉取 JWKS 被中断", e);
        } catch (Exception e) {
            throw AuthException.upstream("拉取 JWKS 失败: " + e.getMessage(), e);
        }
    }

    static Map<String, PublicKey> parse(String body) {
        JsonNode root = MAPPER.readTree(body);
        JsonNode keys = root.get("keys");
        if (keys == null || !keys.isArray()) {
            throw AuthException.upstream("JWKS 缺少 keys 数组", null);
        }
        Map<String, PublicKey> out = new LinkedHashMap<String, PublicKey>();
        for (JsonNode node : keys) {
            String kty = text(node, "kty");
            String use = text(node, "use");
            String alg = text(node, "alg");
            // 只认 RSA 签名密钥：把加密密钥当验签密钥用，行为是"验签永远失败"，很难排查
            if (!"RSA".equals(kty) || (use != null && !"sig".equals(use))
                    || (alg != null && !"RS256".equals(alg))) {
                continue;
            }
            String n = text(node, "n");
            String e = text(node, "e");
            if (n == null || e == null) {
                continue;
            }
            String kid = text(node, "kid");
            out.put(kid == null ? "" : kid, rsaKey(n, e));
        }
        if (out.isEmpty()) {
            throw AuthException.upstream("JWKS 中没有可用的 RS256 签名密钥", null);
        }
        log.debug("[鉴权] JWKS 已刷新，密钥数 {}", out.size());
        return out;
    }

    private static String text(JsonNode node, String field) {
        JsonNode value = node.get(field);
        return value == null || value.isNull() ? null : value.asText();
    }

    private static PublicKey rsaKey(String modulusB64, String exponentB64) {
        try {
            BigInteger modulus = new BigInteger(1, Base64.getUrlDecoder().decode(modulusB64));
            BigInteger exponent = new BigInteger(1, Base64.getUrlDecoder().decode(exponentB64));
            return KeyFactory.getInstance("RSA").generatePublic(new RSAPublicKeySpec(modulus, exponent));
        } catch (Exception e) {
            throw AuthException.upstream("JWKS 公钥解析失败: " + e.getMessage(), e);
        }
    }
}

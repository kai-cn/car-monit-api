package com.ruoyi.base.auth;

import org.springframework.stereotype.Component;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

import java.nio.charset.StandardCharsets;
import java.security.PublicKey;
import java.security.Signature;
import java.time.Duration;
import java.time.Instant;
import java.util.Base64;
import java.util.LinkedHashSet;
import java.util.Set;

/**
 * RS256 紧凑 JWS 验签，只用 JDK 的 {@code java.security}。
 *
 * <p><b>为什么不用现成 JWT 库</b>：这条链路只需要"RS256 + 固定 claim 集"，
 * 引一个库进来反而要跟 Boot 4 的 Jackson 3 抢依赖树；而验签逻辑本身只有 30 行，
 * 写出来比调通一个版本冲突便宜。
 *
 * <p>校验顺序是刻意的：<b>先验签再读 claim</b>。反过来先看 {@code exp} 再验签，
 * 等于让攻击者用任意 payload 触发解析器分支。
 *
 * <p>几个必查项，少一个就是洞：
 * <ul>
 *   <li>{@code alg} 必须是 {@code RS256}——不查就把 {@code alg:none} 变成万能钥匙；</li>
 *   <li>{@code aud} 必须命中本服务——不查就能拿别的服务的 token 来用；</li>
 *   <li>{@code exp - iat ≤ maxTtl}——只查 {@code exp} 不查这个，BFF 签个 30 天的 token 也认；</li>
 *   <li>{@code sub}/{@code jti} 非空——没有主体的身份无法审计。</li>
 * </ul>
 */
@Component
public class Rs256JwtVerifier implements JwtVerifier {

    /** 审批令牌的受众：与用户令牌分开，防止互相顶替。 */
    public static final String APPROVAL_AUDIENCE = "car-monit-api-export";

    private static final ObjectMapper MAPPER = new ObjectMapper();
    private static final Base64.Decoder B64 = Base64.getUrlDecoder();

    private final JwksProvider jwks;
    private final AuthProperties properties;

    public Rs256JwtVerifier(JwksProvider jwks, AuthProperties properties) {
        this.jwks = jwks;
        this.properties = properties;
    }

    @Override
    public PortalPrincipal verify(String compactJwt) {
        Claims claims = verifySignatureAndClaims(compactJwt,
                properties.getAudience(), properties.getMaxTtl());

        String subject = text(claims.payload(), "sub");
        String jti = text(claims.payload(), "jti");
        if (subject == null || subject.isBlank() || jti == null || jti.isBlank()) {
            throw AuthException.unauthenticated("令牌缺少 sub 或 jti");
        }
        return new PortalPrincipal(
                subject,
                text(claims.payload(), "tenantId"),
                stringSet(claims.payload(), "orgScopes"),
                stringSet(claims.payload(), "scopes"),
                jti,
                claims.issuedAt(),
                claims.expiresAt());
    }

    @Override
    public ApprovalToken verifyApproval(String compactJwt) {
        Claims claims = verifySignatureAndClaims(compactJwt,
                APPROVAL_AUDIENCE, properties.getApprovalMaxTtl());

        String approvalId = text(claims.payload(), "approvalId");
        if (approvalId == null || approvalId.isBlank()) {
            throw new AuthException(AuthErrorCode.APPROVAL_INVALID, "审批令牌缺少 approvalId");
        }
        String subject = text(claims.payload(), "sub");
        if (subject == null || subject.isBlank()) {
            throw new AuthException(AuthErrorCode.APPROVAL_INVALID, "审批令牌缺少 sub");
        }
        String jti = text(claims.payload(), "jti");
        return new ApprovalToken(
                approvalId,
                subject,
                stringSet(claims.payload(), "orgScopes"),
                stringSet(claims.payload(), "scopes"),
                jti,
                claims.issuedAt(),
                claims.expiresAt());
    }

    private Claims verifySignatureAndClaims(String token, String expectedAudience, Duration maxTtl) {
        if (token == null || token.isBlank()) {
            throw AuthException.unauthenticated("缺少令牌");
        }
        String[] parts = token.split("\\.", -1);
        if (parts.length != 3) {
            throw AuthException.unauthenticated("令牌格式不合法");
        }

        JsonNode header = json(parts[0], "header");
        String alg = text(header, "alg");
        if (!"RS256".equals(alg)) {
            // alg=none / HS256 换算法攻击的唯一防线
            throw AuthException.unauthenticated("不支持的签名算法 alg=" + alg);
        }

        PublicKey key = jwks.key(text(header, "kid"));
        if (!verifySignature(key, parts[0] + "." + parts[1], parts[2])) {
            throw AuthException.unauthenticated("令牌验签失败");
        }

        JsonNode payload = json(parts[1], "payload");
        Instant now = Instant.now();
        Duration skew = properties.getClockSkew();

        String issuer = text(payload, "iss");
        if (!properties.getIssuer().equals(issuer)) {
            throw AuthException.unauthenticated("签发方不符 iss=" + issuer);
        }
        if (!audienceMatches(payload, expectedAudience)) {
            throw AuthException.unauthenticated("受众不符，期望 " + expectedAudience);
        }

        Instant exp = instant(payload, "exp");
        Instant iat = instant(payload, "iat");
        if (exp == null || iat == null) {
            throw AuthException.unauthenticated("令牌缺少 exp 或 iat");
        }
        if (exp.isBefore(now.minus(skew))) {
            throw AuthException.unauthenticated("令牌已过期");
        }
        if (iat.isAfter(now.plus(skew))) {
            throw AuthException.unauthenticated("令牌签发时间在未来");
        }
        if (Duration.between(iat, exp).compareTo(maxTtl.plus(skew)) > 0) {
            throw AuthException.unauthenticated(
                    "令牌有效期 " + Duration.between(iat, exp).toSeconds() + "s 超过上限 " + maxTtl.toSeconds() + "s");
        }
        Instant nbf = instant(payload, "nbf");
        if (nbf != null && nbf.isAfter(now.plus(skew))) {
            throw AuthException.unauthenticated("令牌尚未生效");
        }
        return new Claims(payload, iat, exp);
    }

    private static boolean verifySignature(PublicKey key, String signingInput, String signaturePart) {
        try {
            Signature verifier = Signature.getInstance("SHA256withRSA");
            verifier.initVerify(key);
            verifier.update(signingInput.getBytes(StandardCharsets.US_ASCII));
            return verifier.verify(B64.decode(signaturePart));
        } catch (IllegalArgumentException e) {
            throw AuthException.unauthenticated("签名段不是合法 base64url");
        } catch (Exception e) {
            throw AuthException.unauthenticated("验签异常: " + e.getMessage());
        }
    }

    private static JsonNode json(String segment, String what) {
        try {
            return MAPPER.readTree(new String(B64.decode(segment), StandardCharsets.UTF_8));
        } catch (IllegalArgumentException e) {
            throw AuthException.unauthenticated("令牌 " + what + " 不是合法 base64url");
        } catch (Exception e) {
            throw AuthException.unauthenticated("令牌 " + what + " 不是合法 JSON");
        }
    }

    private static boolean audienceMatches(JsonNode payload, String expected) {
        JsonNode aud = payload.get("aud");
        if (aud == null || aud.isNull()) {
            return false;
        }
        if (aud.isArray()) {
            for (JsonNode item : aud) {
                if (expected.equals(item.asText())) {
                    return true;
                }
            }
            return false;
        }
        return expected.equals(aud.asText());
    }

    private static String text(JsonNode node, String field) {
        JsonNode value = node.get(field);
        return value == null || value.isNull() ? null : value.asText();
    }

    /** {@code exp}/{@code iat} 是 NumericDate（秒），也容忍 ISO-8601 字符串写法。 */
    private static Instant instant(JsonNode node, String field) {
        JsonNode value = node.get(field);
        if (value == null || value.isNull()) {
            return null;
        }
        if (value.isNumber()) {
            return Instant.ofEpochSecond((long) value.asDouble());
        }
        String raw = value.asText();
        try {
            return Instant.ofEpochSecond(Long.parseLong(raw));
        } catch (NumberFormatException e) {
            return Instant.parse(raw);
        }
    }

    private static Set<String> stringSet(JsonNode node, String field) {
        JsonNode value = node.get(field);
        if (value == null || !value.isArray()) {
            return Set.of();
        }
        Set<String> out = new LinkedHashSet<String>();
        for (JsonNode item : value) {
            String text = item.asText();
            if (text != null && !text.isBlank()) {
                out.add(text);
            }
        }
        return out;
    }

    private record Claims(JsonNode payload, Instant issuedAt, Instant expiresAt) {
    }
}

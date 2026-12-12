package com.ruoyi.base.auth;

import tools.jackson.databind.ObjectMapper;

import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.Signature;
import java.security.interfaces.RSAPublicKey;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 测试用 JWT 工具：造密钥、造 JWKS、签 token。
 *
 * <p>放在测试源里而不是主源：<b>本服务只验签，不持私钥</b>。私钥进了主代码，
 * 早晚会有人在生产配置里塞一个进去。
 *
 * <p>签名逻辑故意独立实现（不复用生产代码），这样"签发→验签"闭环才不是自说自话：
 * 如果两边共用同一个 base64 编码函数，编码错了测试照样绿。
 */
public final class TestJwt {

    private static final ObjectMapper MAPPER = new ObjectMapper();
    private static final Base64.Encoder B64 = Base64.getUrlEncoder().withoutPadding();

    private TestJwt() {
    }

    public static KeyPair keyPair() {
        try {
            KeyPairGenerator generator = KeyPairGenerator.getInstance("RSA");
            generator.initialize(2048);
            return generator.generateKeyPair();
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    public static String jwks(KeyPair pair, String kid) {
        RSAPublicKey pub = (RSAPublicKey) pair.getPublic();
        Map<String, Object> key = new LinkedHashMap<String, Object>();
        key.put("kty", "RSA");
        key.put("use", "sig");
        key.put("alg", "RS256");
        key.put("kid", kid);
        key.put("n", B64.encodeToString(unsigned(pub.getModulus())));
        key.put("e", B64.encodeToString(unsigned(pub.getPublicExponent())));
        Map<String, Object> root = new LinkedHashMap<String, Object>();
        root.put("keys", List.of(key));
        return MAPPER.writeValueAsString(root);
    }

    public static Builder token(KeyPair pair, String kid) {
        return new Builder(pair.getPrivate(), kid);
    }

    /** 链式造 token；默认给一份"合法"的 claim，测试只改需要变的那一项。 */
    public static final class Builder {
        private final PrivateKey key;
        private final String kid;
        private final Map<String, Object> claims = new LinkedHashMap<String, Object>();
        private String alg = "RS256";
        private boolean omitKid;

        private Builder(PrivateKey key, String kid) {
            this.key = key;
            this.kid = kid;
            Instant now = Instant.now();
            claims.put("iss", "car-monit-bff");
            claims.put("aud", "car-monit-api");
            claims.put("sub", "u-1001");
            claims.put("tenantId", "t-360000");
            claims.put("orgScopes", new ArrayList<String>(List.of("ORG-3601", "ORG-3602")));
            claims.put("scopes", new ArrayList<String>(List.of("lake:read", "lake:export")));
            claims.put("jti", "jti-" + now.toEpochMilli());
            claims.put("iat", now.getEpochSecond());
            claims.put("exp", now.plusSeconds(300).getEpochSecond());
        }

        public Builder claim(String name, Object value) {
            claims.put(name, value);
            return this;
        }

        public Builder remove(String name) {
            claims.remove(name);
            return this;
        }

        public Builder alg(String alg) {
            this.alg = alg;
            return this;
        }

        public Builder withoutKid() {
            this.omitKid = true;
            return this;
        }

        public String sign() {
            Map<String, Object> header = new LinkedHashMap<String, Object>();
            header.put("alg", alg);
            header.put("typ", "JWT");
            if (!omitKid) {
                header.put("kid", kid);
            }
            String input = encode(header) + "." + encode(claims);
            return input + "." + B64.encodeToString(signBytes(input));
        }

        private byte[] signBytes(String input) {
            if ("none".equals(alg)) {
                return new byte[0];
            }
            try {
                Signature signer = Signature.getInstance("SHA256withRSA");
                signer.initSign(key);
                signer.update(input.getBytes(StandardCharsets.US_ASCII));
                return signer.sign();
            } catch (Exception e) {
                throw new IllegalStateException(e);
            }
        }

        private static String encode(Map<String, Object> part) {
            return B64.encodeToString(MAPPER.writeValueAsString(part).getBytes(StandardCharsets.UTF_8));
        }
    }

    /** BigInteger.toByteArray 会带前导 0x00，JWK 要求无符号最短编码。 */
    private static byte[] unsigned(BigInteger value) {
        byte[] bytes = value.toByteArray();
        if (bytes.length > 1 && bytes[0] == 0) {
            byte[] trimmed = new byte[bytes.length - 1];
            System.arraycopy(bytes, 1, trimmed, 0, trimmed.length);
            return trimmed;
        }
        return bytes;
    }

    public static PublicKey publicKey(KeyPair pair) {
        return pair.getPublic();
    }
}

package com.ruoyi.base.auth;

import java.security.PublicKey;

/** 固定公钥的 {@link JwksProvider}，让验签单测不必起 HTTP。 */
public final class StaticJwksProvider implements JwksProvider {

    private final String kid;
    private final PublicKey key;

    public StaticJwksProvider(String kid, PublicKey key) {
        this.kid = kid;
        this.key = key;
    }

    @Override
    public PublicKey key(String requestedKid) {
        if (requestedKid != null && !requestedKid.isBlank() && !requestedKid.equals(kid)) {
            throw AuthException.unauthenticated("未知的签名密钥 kid=" + requestedKid);
        }
        return key;
    }
}

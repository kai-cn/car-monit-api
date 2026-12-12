package com.ruoyi.base.auth;

import java.security.PublicKey;

/**
 * 验签公钥来源。
 *
 * <p>抽成接口的唯一理由是<b>测试要能注入固定密钥</b>：让单测去起一个 HTTPS 的 JWKS 端点，
 * 测的就是 HttpClient 而不是鉴权逻辑。
 */
public interface JwksProvider {

    /**
     * 按 {@code kid} 取公钥。
     *
     * @throws AuthException 上游不可用（503）或 kid 不存在（401）
     */
    PublicKey key(String kid);
}

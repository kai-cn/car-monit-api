package com.ruoyi.base.auth;

/**
 * 验签入口。
 *
 * <p>写成接口是为了让过滤器不依赖具体算法：将来 BFF 换 ES256 只改实现，
 * 过滤器和测试都不用动。
 */
public interface JwtVerifier {

    /** 按 {@code traffic.auth.audience} / {@code max-ttl} 校验用户令牌。 */
    PortalPrincipal verify(String compactJwt);

    /**
     * 校验导出审批令牌（{@code aud=car-monit-api-export}，{@code exp-iat≤600s}）。
     *
     * <p>单独一个方法而不是复用 {@link #verify}：审批令牌和用户令牌的受众、有效期上限、
     * 必填 claim 都不同，混用等于给"拿用户令牌调导出"开了口子。
     */
    ApprovalToken verifyApproval(String compactJwt);
}

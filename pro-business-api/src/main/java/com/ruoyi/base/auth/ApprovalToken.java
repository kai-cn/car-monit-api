package com.ruoyi.base.auth;

import java.time.Instant;
import java.util.Set;

/**
 * 已验签的导出审批令牌。
 *
 * @param approvalId 审批单号，后续要去 Backend introspection 换状态
 * @param subject    申请人
 * @param orgScopes  审批覆盖的机构范围（下载时仍要与请求求交）
 * @param scopes     审批授予的 scope（{@code lake:export} / {@code plate:export}）
 * @param jti        令牌 id
 * @param issuedAt   签发时间
 * @param expiresAt  过期时间
 */
public record ApprovalToken(
        String approvalId,
        String subject,
        Set<String> orgScopes,
        Set<String> scopes,
        String jti,
        Instant issuedAt,
        Instant expiresAt) {

    public ApprovalToken {
        orgScopes = orgScopes == null ? Set.of() : Set.copyOf(orgScopes);
        scopes = scopes == null ? Set.of() : Set.copyOf(scopes);
    }

    public boolean hasScope(String scope) {
        return scopes.contains(scope) || scopes.contains("*");
    }
}

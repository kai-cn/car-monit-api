package com.ruoyi.base.auth;

import java.time.Instant;
import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.Set;

/**
 * 已验签的调用者身份。JWT 里有什么就是什么，不做补全。
 *
 * @param subject   用户 id（UUM 主键）
 * @param tenantId  租户
 * @param orgScopes 机构范围。<b>空集合是合法值，但意味着什么都查不到</b>（403），
 *                  不能当成"不限制"——那是权限系统的经典越权洞
 * @param scopes    功能 scope（{@code lake:read} 等）
 * @param jti       令牌 id，用于审计关联
 * @param issuedAt  签发时间
 * @param expiresAt 过期时间
 */
public record PortalPrincipal(
        String subject,
        String tenantId,
        Set<String> orgScopes,
        Set<String> scopes,
        String jti,
        Instant issuedAt,
        Instant expiresAt) {

    public PortalPrincipal {
        orgScopes = orgScopes == null ? Set.of() : Collections.unmodifiableSet(new LinkedHashSet<String>(orgScopes));
        scopes = scopes == null ? Set.of() : Collections.unmodifiableSet(new LinkedHashSet<String>(scopes));
    }

    public boolean hasScope(String scope) {
        return scopes.contains(scope) || scopes.contains("*");
    }

    /** 机构范围是否含该编码；{@code "*"} 表示全省。 */
    public boolean coversOrg(String orgCode) {
        return orgScopes.contains("*") || orgScopes.contains(orgCode);
    }

    /** 日志/审计用的脱敏描述：不含 token 本体，也不含车牌等业务敏感字段。 */
    public String auditLabel() {
        return subject + "@" + tenantId + "#" + jti;
    }
}

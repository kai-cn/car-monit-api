package com.ruoyi.base.auth;

import java.util.Set;

/**
 * UUM 侧身份（opaque token 换来的全量信息）。
 *
 * @param subject  用户 id
 * @param tenantId 租户
 * @param orgScopes <b>全量</b>机构范围——BFF 签 JWT 时直接落进 claim，API 侧据此求交
 * @param scopes   功能 scope
 */
public record UumIdentity(String subject, String tenantId, Set<String> orgScopes, Set<String> scopes) {

    public UumIdentity {
        orgScopes = orgScopes == null ? Set.of() : Set.copyOf(orgScopes);
        scopes = scopes == null ? Set.of() : Set.copyOf(scopes);
    }
}

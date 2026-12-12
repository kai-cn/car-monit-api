package com.ruoyi.base.auth;

import org.springframework.stereotype.Component;

import java.util.Collection;
import java.util.LinkedHashSet;
import java.util.Set;

/**
 * org scope 求交：<b>令牌里能看的</b> ∩ <b>请求里要看的</b>。
 *
 * <p>三条规则，都是 fail-closed：
 * <ol>
 *   <li>令牌 {@code orgScopes} 为空 → 403。空集合意味着"没有授权"，不是"不限制"；</li>
 *   <li>请求没带 orgCodes → 用令牌全量范围（这是"我的辖区"，不是"全省"）；</li>
 *   <li>请求带了 orgCodes 但<b>有任何一个</b>越界 → 403，<b>不静默裁剪</b>。
 *       裁剪看着"更友好"，实际是把一次越权尝试变成一份"看起来完整、实际缺块"的数据——
 *       前端会把它当全省总量展示，错得比报错更贵。</li>
 * </ol>
 */
@Component
public class OrgScopeGuard {

    public Set<String> intersect(PortalPrincipal principal, Collection<String> requested) {
        Set<String> granted = principal.orgScopes();
        if (granted.isEmpty()) {
            throw AuthException.forbidden("账号没有任何机构范围");
        }
        if (requested == null || requested.isEmpty()) {
            return granted;
        }
        Set<String> wanted = new LinkedHashSet<String>();
        for (String code : requested) {
            if (code != null && !code.isBlank()) {
                wanted.add(code.trim());
            }
        }
        if (wanted.isEmpty()) {
            return granted;
        }
        for (String code : wanted) {
            if (!principal.coversOrg(code)) {
                throw new AuthException(AuthErrorCode.FORBIDDEN_SCOPE,
                        "机构 " + code + " 不在授权范围内",
                        java.util.Map.of("orgCode", code));
            }
        }
        return wanted;
    }

    /** 单值版本：{@code orgCode} 为空时返回 {@code null}，表示"不限"（由调用方按全量范围处理）。 */
    public String check(PortalPrincipal principal, String orgCode) {
        if (orgCode == null || orgCode.isBlank()) {
            if (principal.orgScopes().isEmpty()) {
                throw AuthException.forbidden("账号没有任何机构范围");
            }
            return null;
        }
        if (!principal.coversOrg(orgCode.trim())) {
            throw new AuthException(AuthErrorCode.FORBIDDEN_SCOPE,
                    "机构 " + orgCode + " 不在授权范围内",
                    java.util.Map.of("orgCode", orgCode));
        }
        return orgCode.trim();
    }
}

package com.ruoyi.base.auth;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Instant;
import java.util.List;
import java.util.Set;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

/**
 * org scope 求交的三条规则。
 *
 * <p>重点在第 3 条：请求里<b>混入</b>一个越界机构时，必须整单拒绝而不是悄悄裁剪。
 * 裁剪的后果不是"少一行数据"，而是"看起来完整的错数"。
 */
class OrgScopeGuardTest {

    private final OrgScopeGuard guard = new OrgScopeGuard();

    private static PortalPrincipal principal(Set<String> orgScopes) {
        return new PortalPrincipal("u-1", "t-1", orgScopes, Set.of("lake:read"),
                "jti-1", Instant.now(), Instant.now().plusSeconds(300));
    }

    @Test
    @DisplayName("请求不带 orgCodes：用令牌全量范围")
    void emptyRequestUsesGranted() {
        Set<String> result = guard.intersect(principal(Set.of("ORG-3601", "ORG-3602")), List.of());

        assertThat(result).containsExactlyInAnyOrder("ORG-3601", "ORG-3602");
    }

    @Test
    @DisplayName("请求全在范围内：原样返回")
    void subsetPasses() {
        Set<String> result = guard.intersect(principal(Set.of("ORG-3601", "ORG-3602")), List.of("ORG-3601"));

        assertThat(result).containsExactly("ORG-3601");
    }

    @Test
    @DisplayName("orgScopes 为空 → 403（空集合是'没授权'，不是'不限制'）")
    void emptyGrantedForbidden() {
        assertThatThrownBy(() -> guard.intersect(principal(Set.of()), List.of()))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("机构范围")
                .extracting(e -> ((AuthException) e).code())
                .isEqualTo(AuthErrorCode.FORBIDDEN_SCOPE);
    }

    @Test
    @DisplayName("混入一个越界机构 → 整单 403，不静默裁剪")
    void anyOutOfScopeRejectsWholeRequest() {
        assertThatThrownBy(() -> guard.intersect(
                principal(Set.of("ORG-3601")), List.of("ORG-3601", "ORG-9999")))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("ORG-9999")
                .extracting(e -> ((AuthException) e).details().get("orgCode"))
                .isEqualTo("ORG-9999");
    }

    @Test
    @DisplayName("单值检查：空值表示不限，越界 403")
    void singleValueCheck() {
        PortalPrincipal p = principal(Set.of("ORG-3601"));

        assertThat(guard.check(p, null)).isNull();
        assertThat(guard.check(p, "ORG-3601")).isEqualTo("ORG-3601");
        assertThatThrownBy(() -> guard.check(p, "ORG-9999")).isInstanceOf(AuthException.class);
    }

    @Test
    @DisplayName("通配 * 覆盖任意机构")
    void wildcardGranted() {
        assertThat(guard.intersect(principal(Set.of("*")), List.of("ORG-9999")))
                .containsExactly("ORG-9999");
    }
}

package com.ruoyi.base.auth;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.security.KeyPair;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

/**
 * 验签的负向清单。
 *
 * <p>每一条都对应一个真实攻击面，不是为了凑覆盖率：
 * {@code alg=none}、换钥签名、受众错配、有效期超上限——这四条漏任何一条，
 * 前面的身份体系就只剩个装饰。
 */
class Rs256JwtVerifierTest {

    private static final String KID = "bff-2026-12";

    private KeyPair pair;
    private AuthProperties properties;
    private Rs256JwtVerifier verifier;

    @BeforeEach
    void setUp() {
        pair = TestJwt.keyPair();
        properties = new AuthProperties();
        verifier = new Rs256JwtVerifier(new StaticJwksProvider(KID, pair.getPublic()), properties);
    }

    @Test
    @DisplayName("合法令牌解出完整身份")
    void validToken() {
        PortalPrincipal principal = verifier.verify(TestJwt.token(pair, KID).sign());

        assertThat(principal.subject()).isEqualTo("u-1001");
        assertThat(principal.tenantId()).isEqualTo("t-360000");
        assertThat(principal.orgScopes()).containsExactly("ORG-3601", "ORG-3602");
        assertThat(principal.hasScope("lake:read")).isTrue();
        assertThat(principal.coversOrg("ORG-3601")).isTrue();
        assertThat(principal.coversOrg("ORG-9999")).isFalse();
        assertThat(principal.jti()).isNotBlank();
    }

    @Test
    @DisplayName("过期令牌 401")
    void expired() {
        String token = TestJwt.token(pair, KID)
                .claim("iat", Instant.now().minusSeconds(600).getEpochSecond())
                .claim("exp", Instant.now().minusSeconds(60).getEpochSecond())
                .sign();

        assertThatThrownBy(() -> verifier.verify(token))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("过期")
                .extracting(e -> ((AuthException) e).code())
                .isEqualTo(AuthErrorCode.UNAUTHENTICATED);
    }

    @Test
    @DisplayName("alg=none 必须拒（不查 alg 等于万能钥匙）")
    void algNoneRejected() {
        String token = TestJwt.token(pair, KID).alg("none").sign();

        assertThatThrownBy(() -> verifier.verify(token))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("签名算法");
    }

    @Test
    @DisplayName("换一把私钥签名必须拒")
    void forgedSignatureRejected() {
        String token = TestJwt.token(TestJwt.keyPair(), KID).sign();

        assertThatThrownBy(() -> verifier.verify(token))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("验签失败");
    }

    @Test
    @DisplayName("aud 不是本服务必须拒（防跨服务顶替）")
    void wrongAudienceRejected() {
        String token = TestJwt.token(pair, KID).claim("aud", "some-other-service").sign();

        assertThatThrownBy(() -> verifier.verify(token))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("受众");
    }

    @Test
    @DisplayName("iss 不符必须拒")
    void wrongIssuerRejected() {
        String token = TestJwt.token(pair, KID).claim("iss", "evil-bff").sign();

        assertThatThrownBy(() -> verifier.verify(token))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("签发方");
    }

    @Test
    @DisplayName("有效期超过 300s 必须拒（BFF 签长令牌也认，等于没有 300s 上限）")
    void ttlTooLongRejected() {
        String token = TestJwt.token(pair, KID)
                .claim("iat", Instant.now().getEpochSecond())
                .claim("exp", Instant.now().plusSeconds(3600).getEpochSecond())
                .sign();

        assertThatThrownBy(() -> verifier.verify(token))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("超过上限");
    }

    @Test
    @DisplayName("缺 sub 或 jti 必须拒（没有主体的身份无法审计）")
    void missingSubjectRejected() {
        assertThatThrownBy(() -> verifier.verify(TestJwt.token(pair, KID).remove("sub").sign()))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("sub");
        assertThatThrownBy(() -> verifier.verify(TestJwt.token(pair, KID).remove("jti").sign()))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("jti");
    }

    @Test
    @DisplayName("kid 对不上必须拒")
    void unknownKidRejected() {
        String token = TestJwt.token(pair, "bff-2019-01").sign();

        assertThatThrownBy(() -> verifier.verify(token))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("kid");
    }

    @Test
    @DisplayName("格式不合法 401，不是 500")
    void malformedRejected() {
        assertThatThrownBy(() -> verifier.verify("not-a-jwt"))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("格式");
        assertThatThrownBy(() -> verifier.verify("a.b.c"))
                .isInstanceOf(AuthException.class);
    }

    @Test
    @DisplayName("审批令牌：受众独立，用户令牌不能拿去导出")
    void userTokenIsNotApprovalToken() {
        String userToken = TestJwt.token(pair, KID).sign();

        assertThatThrownBy(() -> verifier.verifyApproval(userToken))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("受众");
    }

    @Test
    @DisplayName("审批令牌：有效期上限 600s")
    void approvalTtlCapped() {
        String token = TestJwt.token(pair, KID)
                .claim("aud", Rs256JwtVerifier.APPROVAL_AUDIENCE)
                .claim("approvalId", "AP-2026-0001")
                .claim("iat", Instant.now().getEpochSecond())
                .claim("exp", Instant.now().plusSeconds(900).getEpochSecond())
                .sign();

        assertThatThrownBy(() -> verifier.verifyApproval(token))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("超过上限");
    }

    @Test
    @DisplayName("审批令牌：合法时解出 approvalId 与 scope")
    void validApprovalToken() {
        String token = TestJwt.token(pair, KID)
                .claim("aud", Rs256JwtVerifier.APPROVAL_AUDIENCE)
                .claim("approvalId", "AP-2026-0001")
                .claim("orgScopes", List.of("ORG-3601"))
                .claim("scopes", List.of("lake:export", "plate:export"))
                .sign();

        ApprovalToken approval = verifier.verifyApproval(token);

        assertThat(approval.approvalId()).isEqualTo("AP-2026-0001");
        assertThat(approval.subject()).isEqualTo("u-1001");
        assertThat(approval.orgScopes()).containsExactly("ORG-3601");
        assertThat(approval.hasScope("plate:export")).isTrue();
    }

    @Test
    @DisplayName("审批令牌缺 approvalId 必须拒")
    void approvalWithoutIdRejected() {
        String token = TestJwt.token(pair, KID)
                .claim("aud", Rs256JwtVerifier.APPROVAL_AUDIENCE)
                .sign();

        assertThatThrownBy(() -> verifier.verifyApproval(token))
                .isInstanceOf(AuthException.class)
                .hasMessageContaining("approvalId")
                .extracting(e -> ((AuthException) e).code())
                .isEqualTo(AuthErrorCode.APPROVAL_INVALID);
    }

    @Test
    @DisplayName("orgScopes 为空是合法身份，但覆盖不了任何机构")
    void emptyScopesIsValidButCoversNothing() {
        PortalPrincipal principal = verifier.verify(
                TestJwt.token(pair, KID).claim("orgScopes", List.of()).sign());

        assertThat(principal.orgScopes()).isEmpty();
        assertThat(principal.coversOrg("ORG-3601")).isFalse();
    }

    @Test
    @DisplayName("通配 * 覆盖任意机构")
    void wildcardScope() {
        PortalPrincipal principal = verifier.verify(
                TestJwt.token(pair, KID).claim("orgScopes", List.of("*")).sign());

        assertThat(principal.coversOrg("ORG-9999")).isTrue();
    }

    @Test
    @DisplayName("details 不带内部异常信息")
    void detailsDoNotLeakInternals() {
        AuthException e = new AuthException(AuthErrorCode.FORBIDDEN_SCOPE, "机构越界",
                Map.of("orgCode", "ORG-9999"));

        assertThat(e.details()).containsOnlyKeys("orgCode");
    }
}

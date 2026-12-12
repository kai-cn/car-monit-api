package com.ruoyi.base.v3.export.approval;

import com.ruoyi.base.auth.ApprovalToken;
import com.ruoyi.base.auth.AuthErrorCode;
import com.ruoyi.base.auth.AuthErrorWriter;
import com.ruoyi.base.auth.AuthException;
import com.ruoyi.base.auth.AuthProperties;
import com.ruoyi.base.auth.JwtVerifier;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;
import java.util.LinkedHashSet;
import java.util.Set;

/**
 * 导出审批闸门：只挂在"新建导出"和"下载导出"上。
 *
 * <p><b>为什么不用 Spring Security 的授权规则</b>：审批令牌和用户令牌共用
 * {@code Authorization} 头，但受众不同。放进 SecurityFilterChain 就得写
 * "这条路径用哪个 verifier"的分支，而分支一多就会有人加错；单独一个过滤器、
 * 只挂三个路径，改错的面小得多。
 *
 * <p>四类拒绝，都是 fail-closed：
 * <table border="1">
 *   <caption>拒绝矩阵</caption>
 *   <tr><th>场景</th><th>结果</th></tr>
 *   <tr><td>只有 {@code X-Internal-Token}（共享令牌）</td><td>403 APPROVAL_INVALID</td></tr>
 *   <tr><td>没有令牌</td><td>403 APPROVAL_INVALID</td></tr>
 *   <tr><td>令牌伪造/过期/{@code exp-iat>600s}/scope 不足</td><td>403 APPROVAL_INVALID</td></tr>
 *   <tr><td>审批单不存在、已撤销、已消费</td><td>403 APPROVAL_INVALID</td></tr>
 *   <tr><td>introspection 不可用</td><td><b>503</b>（不是 403，也不能放行）</td></tr>
 * </table>
 *
 * <p>共享令牌在这里被明确拒绝：它能触发"重跑已存在的运维任务"，那是机器动作；
 * 而"新建一份含车牌的导出"是用户行为，必须有人签字。
 */
public class ExportApprovalFilter extends OncePerRequestFilter {

    private static final Logger log = LoggerFactory.getLogger(ExportApprovalFilter.class);

    /** 下游可读的审批上下文，避免 Controller 再解析一遍 token。 */
    public static final String ATTR_APPROVAL_ID = "traffic.approval.id";
    public static final String ATTR_APPROVAL_ORGS = "traffic.approval.orgScopes";
    public static final String ATTR_APPROVAL_SUBJECT = "traffic.approval.subject";

    private final JwtVerifier verifier;
    private final ApprovalIntrospector introspector;
    private final AuthProperties authProperties;
    private final ApprovalProperties approvalProperties;

    public ExportApprovalFilter(JwtVerifier verifier,
                                ApprovalIntrospector introspector,
                                AuthProperties authProperties,
                                ApprovalProperties approvalProperties) {
        this.verifier = verifier;
        this.introspector = introspector;
        this.authProperties = authProperties;
        this.approvalProperties = approvalProperties;
    }

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
            throws ServletException, IOException {
        if (!approvalProperties.isEnabled() || !authProperties.isEnabled()) {
            chain.doFilter(request, response);
            return;
        }
        try {
            authorize(request);
        } catch (AuthException e) {
            AuthErrorWriter.write(request, response, e);
            return;
        }
        chain.doFilter(request, response);
    }

    private void authorize(HttpServletRequest request) {
        String header = request.getHeader("Authorization");
        if (header == null || !header.startsWith("Bearer ")) {
            throw new AuthException(AuthErrorCode.APPROVAL_INVALID,
                    "导出需要审批令牌（Authorization: Bearer <approvalToken>）；"
                            + "X-Internal-Token 只能重跑已存在的运维任务");
        }

        ApprovalToken token;
        try {
            token = verifier.verifyApproval(header.substring("Bearer ".length()).trim());
        } catch (AuthException e) {
            if (e.code() == AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE) {
                throw e;
            }
            // 验签/过期一律翻译成审批语义：前端要能区分"该重新登录"和"该重新申请审批"
            throw new AuthException(AuthErrorCode.APPROVAL_INVALID, "审批令牌无效：" + e.getMessage());
        }

        String requiredScope = approvalProperties.getRequiredScope();
        if (requiredScope != null && !requiredScope.isBlank() && !token.hasScope(requiredScope)) {
            throw new AuthException(AuthErrorCode.APPROVAL_INVALID,
                    "审批令牌缺少 scope " + requiredScope);
        }

        ApprovalState state = introspector.introspect(token.approvalId());
        if (!state.approved()) {
            throw new AuthException(AuthErrorCode.APPROVAL_INVALID,
                    "审批单 " + token.approvalId() + " 状态为 " + state.status() + "，不可导出");
        }

        Set<String> effective = intersect(token.orgScopes(), state.orgScopes());
        if (effective.isEmpty()) {
            // 令牌说能看 A，审批单只批了 B：没有交集就等于没批
            throw new AuthException(AuthErrorCode.APPROVAL_INVALID,
                    "审批范围与令牌机构范围无交集");
        }

        request.setAttribute(ATTR_APPROVAL_ID, state.approvalId());
        request.setAttribute(ATTR_APPROVAL_SUBJECT, token.subject());
        request.setAttribute(ATTR_APPROVAL_ORGS, effective);
        log.info("[导出审批] 放行 approvalId={} subject={} orgs={}",
                state.approvalId(), token.subject(), effective);
    }

    /** 一侧为空表示"该侧不限"，取另一侧；两侧都有则求交。 */
    private static Set<String> intersect(Set<String> tokenScopes, Set<String> approvalScopes) {
        if (approvalScopes == null || approvalScopes.isEmpty()) {
            return tokenScopes;
        }
        if (tokenScopes == null || tokenScopes.isEmpty()) {
            return approvalScopes;
        }
        Set<String> out = new LinkedHashSet<String>(tokenScopes);
        out.retainAll(approvalScopes);
        return out;
    }
}

package com.ruoyi.base.v3.export.approval;

import com.ruoyi.base.auth.AuthErrorCode;
import com.ruoyi.base.auth.AuthException;

/**
 * 审批单 introspection：拿 {@code approvalId} 去 Backend 问"这张单现在还算数吗"。
 *
 * <p><b>为什么验了签还要问一次</b>：令牌只有 600s 生命，但审批可以在 600s 内被撤销
 * （申请人撤回、主管驳回、机构范围变更）。只验签等于承认"签出去就永久有效"。
 *
 * <p>实现必须 fail-closed：任何失败抛
 * {@link AuthErrorCode#AUTHZ_UPSTREAM_UNAVAILABLE}（503），<b>不得当成"没查到就放行"</b>。
 */
public interface ApprovalIntrospector {

    ApprovalState introspect(String approvalId);

    /** 上游不可用时的统一出口，避免每个实现各写一套 503 文案。 */
    static AuthException unavailable(String message, Throwable cause) {
        return new AuthException(AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE, message, null, cause);
    }
}

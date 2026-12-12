package com.ruoyi.base.auth;

import org.springframework.http.HttpStatus;

/**
 * 鉴权错误码：与 {@code appendix/F-portal-metrics-openapi.yaml} 的 {@code ErrorBody.code}
 * 枚举逐字一致，前端按 code 分支，不解析 message。
 *
 * <p>{@link #retryable} 是给客户端的行为指令，不是修辞：{@code true} 表示"同样的请求稍后重发
 * 可能成功"，前端可以自动重试；{@code false} 表示重发一万次也一样，必须换 token 或换人。
 * 把 503 标成不可重试，前端就会把上游抖动显示成"权限不足"。
 */
public enum AuthErrorCode {

    /** 没有 token、token 格式不对、验签失败、过期、iss/aud 不符。 */
    UNAUTHENTICATED(HttpStatus.UNAUTHORIZED, false),

    /** 有身份，但机构范围/scope 不允许这次查询。 */
    FORBIDDEN_SCOPE(HttpStatus.FORBIDDEN, false),

    /** 导出审批缺失、伪造、过期，或与 introspection 结果不符。 */
    APPROVAL_INVALID(HttpStatus.FORBIDDEN, false),

    /** 触发限流。 */
    RATE_LIMITED(HttpStatus.TOO_MANY_REQUESTS, true),

    /** UUM / 审批 introspection 不可用。<b>必须 503，不得降级放行。</b> */
    AUTHZ_UPSTREAM_UNAVAILABLE(HttpStatus.SERVICE_UNAVAILABLE, true),

    /** 兜底。 */
    INTERNAL(HttpStatus.INTERNAL_SERVER_ERROR, false);

    private final HttpStatus status;
    private final boolean retryable;

    AuthErrorCode(HttpStatus status, boolean retryable) {
        this.status = status;
        this.retryable = retryable;
    }

    public HttpStatus status() {
        return status;
    }

    public boolean retryable() {
        return retryable;
    }
}

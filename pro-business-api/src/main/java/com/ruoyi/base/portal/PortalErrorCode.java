package com.ruoyi.base.portal;

import org.springframework.http.HttpStatus;

/**
 * Portal 错误码，与 OpenAPI {@code ErrorBody.code} 枚举逐字一致。
 *
 * <p>与 {@link com.ruoyi.base.auth.AuthErrorCode} 分开：那张表管"你是谁"，
 * 这张表管"这次查询行不行"。混在一起会让 {@code @ExceptionHandler} 互相抢，
 * 也会让前端没法按域分支。
 */
public enum PortalErrorCode {

    INVALID_ARGUMENT(HttpStatus.BAD_REQUEST, false),
    INVALID_VEHICLE_REF(HttpStatus.BAD_REQUEST, false),
    NOT_FOUND(HttpStatus.NOT_FOUND, false),
    CONFLICT(HttpStatus.CONFLICT, false),
    UNPROCESSABLE_QUERY(HttpStatus.UNPROCESSABLE_ENTITY, false),
    RATE_LIMITED(HttpStatus.TOO_MANY_REQUESTS, true),
    DATA_UNAVAILABLE(HttpStatus.SERVICE_UNAVAILABLE, true),
    UPSTREAM_TIMEOUT(HttpStatus.GATEWAY_TIMEOUT, true),
    INTERNAL(HttpStatus.INTERNAL_SERVER_ERROR, false);

    private final HttpStatus status;
    private final boolean retryable;

    PortalErrorCode(HttpStatus status, boolean retryable) {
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

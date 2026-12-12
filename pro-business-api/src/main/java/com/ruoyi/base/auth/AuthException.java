package com.ruoyi.base.auth;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 鉴权失败。继承 {@link RuntimeException} 而不是受检异常：过滤器链里没有地方可以 catch，
 * 一路抛到 {@link AuthErrorWriter} 才是唯一出路，受检异常只会逼出空 catch。
 */
public class AuthException extends RuntimeException {

    private static final long serialVersionUID = 1L;

    private final AuthErrorCode code;
    private final transient Map<String, Object> details;

    public AuthException(AuthErrorCode code, String message) {
        this(code, message, Collections.emptyMap(), null);
    }

    public AuthException(AuthErrorCode code, String message, Map<String, Object> details) {
        this(code, message, details, null);
    }

    public AuthException(AuthErrorCode code, String message, Map<String, Object> details, Throwable cause) {
        super(message, cause);
        this.code = code;
        this.details = details == null ? Collections.emptyMap() : new LinkedHashMap<String, Object>(details);
    }

    public AuthErrorCode code() {
        return code;
    }

    public Map<String, Object> details() {
        return Collections.unmodifiableMap(details);
    }

    /** 常用简写：401。 */
    public static AuthException unauthenticated(String message) {
        return new AuthException(AuthErrorCode.UNAUTHENTICATED, message);
    }

    /** 常用简写：403（机构/scope 越界）。 */
    public static AuthException forbidden(String message) {
        return new AuthException(AuthErrorCode.FORBIDDEN_SCOPE, message);
    }

    /** 常用简写：503（上游不可用，绝不降级放行）。 */
    public static AuthException upstream(String message, Throwable cause) {
        return new AuthException(AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE, message,
                Collections.emptyMap(), cause);
    }
}

package com.ruoyi.base.portal;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;

/** Portal 查询失败。与 {@code AuthException} 同构，但错误码表不同域。 */
public class PortalException extends RuntimeException {

    private static final long serialVersionUID = 1L;

    private final PortalErrorCode code;
    private final transient Map<String, Object> details;

    public PortalException(PortalErrorCode code, String message) {
        this(code, message, Collections.emptyMap(), null);
    }

    public PortalException(PortalErrorCode code, String message, Map<String, Object> details) {
        this(code, message, details, null);
    }

    public PortalException(PortalErrorCode code, String message, Map<String, Object> details, Throwable cause) {
        super(message, cause);
        this.code = code;
        this.details = details == null ? Collections.emptyMap() : new LinkedHashMap<String, Object>(details);
    }

    public PortalErrorCode code() {
        return code;
    }

    public Map<String, Object> details() {
        return Collections.unmodifiableMap(details);
    }

    public static PortalException invalid(String field, String message) {
        return new PortalException(PortalErrorCode.INVALID_ARGUMENT, message, Map.of("field", field));
    }

    public static PortalException unavailable(String message) {
        return new PortalException(PortalErrorCode.DATA_UNAVAILABLE, message);
    }
}

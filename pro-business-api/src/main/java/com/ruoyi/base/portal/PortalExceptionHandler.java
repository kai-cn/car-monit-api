package com.ruoyi.base.portal;

import jakarta.servlet.http.HttpServletRequest;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Portal 错误体：与鉴权错误体同结构（{@code requestId/code/message/retryable/details}），
 * 前端只需要一套解析代码。
 */
@RestControllerAdvice
public class PortalExceptionHandler {

    public static final String REQUEST_ID_HEADER = "X-Request-Id";

    @ExceptionHandler(PortalException.class)
    public ResponseEntity<Map<String, Object>> handle(PortalException e, HttpServletRequest request) {
        String requestId = com.ruoyi.base.auth.AuthErrorWriter.requestId(request);
        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("requestId", requestId);
        body.put("code", e.code().name());
        body.put("message", e.getMessage());
        body.put("retryable", e.code().retryable());
        body.put("details", e.details());
        return ResponseEntity.status(e.code().status().value())
                .header(REQUEST_ID_HEADER, requestId)
                .body(body);
    }
}

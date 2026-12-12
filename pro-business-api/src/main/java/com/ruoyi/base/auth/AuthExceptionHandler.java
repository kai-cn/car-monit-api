package com.ruoyi.base.auth;

import jakarta.servlet.http.HttpServletRequest;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;

import java.util.Map;

/**
 * 把 Controller 里抛出的 {@link AuthException}（典型来源：{@link OrgScopeGuard}）
 * 翻译成契约里的 {@code ErrorBody}。
 *
 * <p>没有这个 advice，越界请求会变成 500——前端拿到 500 会当"服务坏了"重试，
 * 而后台看到的是一条条无意义的堆栈，真实的越权尝试反而被埋在噪音里。
 */
@RestControllerAdvice
public class AuthExceptionHandler {

    @ExceptionHandler(AuthException.class)
    public ResponseEntity<Map<String, Object>> handle(AuthException e, HttpServletRequest request) {
        String requestId = AuthErrorWriter.requestId(request);
        AuthErrorWriter.logFailure(requestId, e);
        return ResponseEntity.status(e.code().status().value())
                .header(AuthErrorWriter.REQUEST_ID_HEADER, requestId)
                .body(AuthErrorWriter.body(requestId, e));
    }
}

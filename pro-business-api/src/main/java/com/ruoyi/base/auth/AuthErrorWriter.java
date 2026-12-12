package com.ruoyi.base.auth;

import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.MediaType;
import tools.jackson.databind.ObjectMapper;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;

/**
 * 把 {@link AuthException} 写成 OpenAPI 的 {@code ErrorBody}。
 *
 * <p>只写 5 个字段（{@code requestId/code/message/retryable/details}），不多写也不少写：
 * 多写字段会诱使前端解析非契约字段，少写 {@code retryable} 前端就只能靠状态码猜。
 *
 * <p><b>不写内部异常信息</b>：{@code details} 只放调用方本来就知道的东西（比如越界的
 * orgCode），上游异常的 message 里常带内网地址和 SQL，进响应体等于送情报。
 */
public final class AuthErrorWriter {

    private static final Logger log = LoggerFactory.getLogger(AuthErrorWriter.class);
    private static final ObjectMapper MAPPER = new ObjectMapper();

    public static final String REQUEST_ID_HEADER = "X-Request-Id";

    private AuthErrorWriter() {
    }

    /** 请求 id：优先用网关传下来的，没有就生成。响应头也回写一份，方便前端贴日志。 */
    public static String requestId(HttpServletRequest request) {
        String provided = request.getHeader(REQUEST_ID_HEADER);
        String id = provided == null || provided.isBlank() ? UUID.randomUUID().toString() : provided.trim();
        request.setAttribute(REQUEST_ID_HEADER, id);
        return id;
    }

    public static void write(HttpServletRequest request, HttpServletResponse response, AuthException e)
            throws IOException {
        String requestId = requestId(request);
        Map<String, Object> body = body(requestId, e);

        response.setStatus(e.code().status().value());
        response.setCharacterEncoding(StandardCharsets.UTF_8.name());
        response.setContentType(MediaType.APPLICATION_JSON_VALUE);
        response.setHeader(REQUEST_ID_HEADER, requestId);
        response.getWriter().write(MAPPER.writeValueAsString(body));

        logFailure(requestId, e);
    }

    /** 统一的 ErrorBody 结构；{@code @RestControllerAdvice} 也用它，避免两处字段名漂移。 */
    public static Map<String, Object> body(String requestId, AuthException e) {
        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("requestId", requestId);
        body.put("code", e.code().name());
        body.put("message", e.getMessage());
        body.put("retryable", e.code().retryable());
        body.put("details", e.details());
        return body;
    }

    public static void logFailure(String requestId, AuthException e) {
        if (e.code() == AuthErrorCode.AUTHZ_UPSTREAM_UNAVAILABLE) {
            // 503 必须留痕：这是"用户看到不可用"的唯一证据，排查时要能对上时间点
            log.warn("[鉴权] 上游不可用 requestId={} {}", requestId, e.getMessage());
        } else {
            log.debug("[鉴权] 拒绝 requestId={} code={} {}", requestId, e.code(), e.getMessage());
        }
    }
}

package com.ruoyi.base.v3.export.approval;

import com.ruoyi.base.auth.AuthErrorCode;
import com.ruoyi.base.auth.AuthException;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.LinkedHashSet;
import java.util.Set;

/**
 * 调 Backend 的 {@code POST /api/backend/v1/approvals/{approvalId}/verify}。
 *
 * <p><b>mTLS 由基础设施负责</b>：生产上本服务只与本机 sidecar（或 mesh）说明文 HTTP，
 * 出网那一段由 sidecar 出示设备证书。把证书塞进 JVM 里，换证书就要重启服务，
 * 而重启一次鉴权链路意味着全站 503——这个代价不值得。
 *
 * <p>不做缓存：审批状态是"现在算不算数"，缓存 60s 就等于给撤销操作开了 60s 的空窗。
 */
public class HttpApprovalIntrospector implements ApprovalIntrospector {

    private static final Logger log = LoggerFactory.getLogger(HttpApprovalIntrospector.class);
    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final String baseUrl;
    private final Duration timeout;
    private final HttpClient http;

    public HttpApprovalIntrospector(String baseUrl, Duration timeout, HttpClient http) {
        this.baseUrl = baseUrl;
        this.timeout = timeout;
        this.http = http;
    }

    @Override
    public ApprovalState introspect(String approvalId) {
        if (baseUrl == null || baseUrl.isBlank()) {
            throw ApprovalIntrospector.unavailable("未配置 traffic.auth.approval.introspection-url", null);
        }
        String url = trimTrailingSlash(baseUrl) + "/" + approvalId + "/verify";
        try {
            HttpRequest request = HttpRequest.newBuilder(URI.create(url))
                    .timeout(timeout)
                    .header("Accept", "application/json")
                    .POST(HttpRequest.BodyPublishers.ofString("{}", StandardCharsets.UTF_8))
                    .build();
            HttpResponse<String> response = http.send(request, HttpResponse.BodyHandlers.ofString());
            int status = response.statusCode();
            if (status == 404) {
                // 单号不存在 = 这张审批单不成立，是业务拒绝，不是上游故障
                return new ApprovalState(approvalId, "NOT_FOUND", Set.of(), false);
            }
            if (status != 200) {
                throw ApprovalIntrospector.unavailable("审批 introspection 返回 " + status, null);
            }
            return parse(approvalId, response.body());
        } catch (AuthException e) {
            throw e;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw ApprovalIntrospector.unavailable("审批 introspection 被中断", e);
        } catch (Exception e) {
            log.warn("[导出审批] introspection 失败 approvalId={} {}", approvalId, e.getMessage());
            throw ApprovalIntrospector.unavailable("审批 introspection 失败: " + e.getMessage(), e);
        }
    }

    static ApprovalState parse(String approvalId, String body) {
        JsonNode root = MAPPER.readTree(body);
        JsonNode idNode = root.get("approvalId");
        String returnedId = idNode == null || idNode.isNull() ? approvalId : idNode.asText();
        if (!approvalId.equals(returnedId)) {
            // 回来的单号对不上：要么 Backend 串了，要么中间人改包。两种都不能放行
            throw new AuthException(AuthErrorCode.APPROVAL_INVALID,
                    "introspection 返回的 approvalId 与请求不一致");
        }
        JsonNode statusNode = root.get("status");
        String status = statusNode == null || statusNode.isNull() ? "UNKNOWN" : statusNode.asText();
        JsonNode consumedNode = root.get("consumed");
        boolean consumed = consumedNode != null && consumedNode.isBoolean() && consumedNode.asBoolean();

        Set<String> orgScopes = new LinkedHashSet<String>();
        JsonNode scopes = root.get("orgScopes");
        if (scopes != null && scopes.isArray()) {
            for (JsonNode item : scopes) {
                String code = item.asText();
                if (code != null && !code.isBlank()) {
                    orgScopes.add(code);
                }
            }
        }
        return new ApprovalState(returnedId, status, orgScopes, consumed);
    }

    private static String trimTrailingSlash(String url) {
        return url.endsWith("/") ? url.substring(0, url.length() - 1) : url;
    }
}

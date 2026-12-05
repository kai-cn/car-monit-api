/*
 * @description 极简 ES HTTP 客户端。刻意不引入官方 Java Client：
 *              1) 生产 Flink 作业只需 bulk/index/delete 三个接口，官方 client 会带来版本耦合；
 *              2) bulk 的部分失败必须逐条解析 items[]，官方 client 的异常模型容易把 207 当成功；
 *              3) 兼容 JDK 8（HttpURLConnection），不把运行时绑到 JDK 11。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.search;

import com.ruoyi.flink.common.util.Json;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Map;

/**
 * ES REST 客户端（线程安全：每次请求独立连接）。
 */
public final class EsHttpClient {

    private final String baseUrl;
    private final String authHeader;
    private final int connectTimeoutMs;
    private final int readTimeoutMs;

    public EsHttpClient(String baseUrl, String username, String password) {
        this(baseUrl, username, password, 3000, 30000);
    }

    public EsHttpClient(String baseUrl, String username, String password,
                        int connectTimeoutMs, int readTimeoutMs) {
        String url = baseUrl == null ? "" : baseUrl.trim();
        while (url.endsWith("/")) {
            url = url.substring(0, url.length() - 1);
        }
        this.baseUrl = url;
        if (username != null && !username.isEmpty()) {
            String token = username + ":" + (password == null ? "" : password);
            this.authHeader = "Basic " + Base64.getEncoder().encodeToString(token.getBytes(StandardCharsets.UTF_8));
        } else {
            this.authHeader = null;
        }
        this.connectTimeoutMs = connectTimeoutMs;
        this.readTimeoutMs = readTimeoutMs;
    }

    public String baseUrl() {
        return baseUrl;
    }

    public Response get(String path) throws IOException {
        return execute("GET", path, null, null);
    }

    public Response putJson(String path, String json) throws IOException {
        return execute("PUT", path, json, "application/json");
    }

    public Response postJson(String path, String json) throws IOException {
        return execute("POST", path, json, "application/json");
    }

    public Response delete(String path) throws IOException {
        return execute("DELETE", path, null, null);
    }

    /**
     * 带 body 的 DELETE。ES 的 `DELETE /_pit` 要求 body 里给 `{"id": "..."}`，
     * 不带 body 会 400（`[id] is required`）—— 调用方若把异常吞掉，PIT 就永远不释放。
     */
    public Response deleteJson(String path, String json) throws IOException {
        return execute("DELETE", path, json, "application/json");
    }

    public Response bulk(String ndjson) throws IOException {
        return execute("POST", "/_bulk", ndjson, "application/x-ndjson");
    }

    /**
     * 解析 bulk 响应。调用方必须逐条处理，不能只看 HTTP 状态码。
     */
    @SuppressWarnings("unchecked")
    public static BulkResult parseBulk(String responseBody) {
        BulkResult result = new BulkResult();
        if (responseBody == null || responseBody.trim().isEmpty()) {
            result.setParseError("empty response");
            return result;
        }
        Map<String, Object> root;
        try {
            root = Json.mapper().readValue(responseBody, Map.class);
        } catch (Exception e) {
            result.setParseError("invalid json: " + e.getMessage());
            return result;
        }
        result.setErrors(Boolean.TRUE.equals(root.get("errors")));
        Object itemsObj = root.get("items");
        if (!(itemsObj instanceof List)) {
            result.setParseError("no items[]");
            return result;
        }
        for (Object itemObj : (List<Object>) itemsObj) {
            if (!(itemObj instanceof Map)) {
                continue;
            }
            Map<String, Object> item = (Map<String, Object>) itemObj;
            for (Map.Entry<String, Object> e : item.entrySet()) {
                String opType = e.getKey();
                Map<String, Object> detail = (Map<String, Object>) e.getValue();
                BulkItemResult r = new BulkItemResult();
                r.setOperation(opType);
                r.setIndex(str(detail.get("_index")));
                r.setId(str(detail.get("_id")));
                r.setStatus(detail.get("status") == null ? 0 : ((Number) detail.get("status")).intValue());
                // result: created / updated / deleted / noop / not_found
                // noop 是「内容与现有文档完全一致，没有实际写入」——这是唯一可靠的去重信号：
                // external_gte 下同版本重复事件会被直接接受（不报 409），只能靠 noop 识别。
                r.setResult(str(detail.get("result")));
                Object error = detail.get("error");
                if (error instanceof Map) {
                    Map<String, Object> err = (Map<String, Object>) error;
                    r.setErrorType(str(err.get("type")));
                    r.setErrorReason(str(err.get("reason")));
                }
                result.getItems().add(r);
            }
        }
        return result;
    }

    private Response execute(String method, String path, String body, String contentType) throws IOException {
        HttpURLConnection conn = null;
        try {
            URL url = new URL(baseUrl + path);
            conn = (HttpURLConnection) url.openConnection();
            conn.setRequestMethod(method);
            conn.setConnectTimeout(connectTimeoutMs);
            conn.setReadTimeout(readTimeoutMs);
            conn.setRequestProperty("Accept", "application/json");
            if (authHeader != null) {
                conn.setRequestProperty("Authorization", authHeader);
            }
            if (body != null) {
                byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
                conn.setDoOutput(true);
                conn.setRequestProperty("Content-Type", contentType);
                conn.setFixedLengthStreamingMode(bytes.length);
                OutputStream out = conn.getOutputStream();
                try {
                    out.write(bytes);
                } finally {
                    out.close();
                }
            }
            int status = conn.getResponseCode();
            InputStream in = status >= 400 ? conn.getErrorStream() : conn.getInputStream();
            String text = readAll(in);
            return new Response(status, text);
        } finally {
            if (conn != null) {
                conn.disconnect();
            }
        }
    }

    private static String readAll(InputStream in) throws IOException {
        if (in == null) {
            return "";
        }
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int n;
        try {
            while ((n = in.read(buf)) >= 0) {
                out.write(buf, 0, n);
            }
        } finally {
            in.close();
        }
        return new String(out.toByteArray(), StandardCharsets.UTF_8);
    }

    private static String str(Object value) {
        return value == null ? null : String.valueOf(value);
    }

    /** HTTP 响应。 */
    public static final class Response {
        private final int status;
        private final String body;

        Response(int status, String body) {
            this.status = status;
            this.body = body;
        }

        public int status() {
            return status;
        }

        public String body() {
            return body;
        }

        public boolean ok() {
            return status >= 200 && status < 300;
        }

        public String errorSummary() {
            return "HTTP " + status + ": " + (body == null ? "" : body.substring(0, Math.min(300, body.length())));
        }
    }

    /** bulk 汇总。 */
    public static final class BulkResult {
        private boolean errors;
        private String parseError;
        private final List<BulkItemResult> items = new ArrayList<BulkItemResult>();

        public boolean hasErrors() {
            return errors;
        }

        public void setErrors(boolean errors) {
            this.errors = errors;
        }

        public String getParseError() {
            return parseError;
        }

        public void setParseError(String parseError) {
            this.parseError = parseError;
        }

        public List<BulkItemResult> getItems() {
            return items;
        }
    }

    /** bulk 单条结果。 */
    public static final class BulkItemResult {
        private String operation;
        private String index;
        private String id;
        private int status;
        private String result;
        private String errorType;
        private String errorReason;

        public String getOperation() {
            return operation;
        }

        public void setOperation(String operation) {
            this.operation = operation;
        }

        public String getIndex() {
            return index;
        }

        public void setIndex(String index) {
            this.index = index;
        }

        public String getId() {
            return id;
        }

        public void setId(String id) {
            this.id = id;
        }

        public int getStatus() {
            return status;
        }

        public void setStatus(int status) {
            this.status = status;
        }

        /** bulk item 的 result 字段：created / updated / deleted / noop / not_found。 */
        public String getResult() {
            return result;
        }

        public void setResult(String result) {
            this.result = result;
        }

        public String getErrorType() {
            return errorType;
        }

        public void setErrorType(String errorType) {
            this.errorType = errorType;
        }

        public String getErrorReason() {
            return errorReason;
        }

        public void setErrorReason(String errorReason) {
            this.errorReason = errorReason;
        }

        public boolean isSuccess() {
            return status >= 200 && status < 300;
        }

        /** 已存在更高版本：视为成功（幂等）。 */
        public boolean isVersionConflict() {
            return status == 409 && errorType != null && errorType.contains("version_conflict");
        }

        /** 删除不存在的文档：视为成功。 */
        public boolean isDeleteNotFound() {
            return status == 404 && "delete".equals(operation);
        }

        public boolean isRetryable() {
            return status == 429 || status >= 500;
        }

        public boolean isPermanent() {
            return status == 400 || status == 403 || status == 404 && !"delete".equals(operation);
        }
    }
}

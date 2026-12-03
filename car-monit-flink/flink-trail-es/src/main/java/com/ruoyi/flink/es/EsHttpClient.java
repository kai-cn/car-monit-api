/*
 * @description 轻量 Elasticsearch HTTP 客户端。只用 JDK 的 HttpURLConnection，不引入 ES 官方客户端，
 *              原因有三：1) 同步任务只需要 _bulk/_count/_search 三个接口，官方客户端会带来
 *              Lucene/Netty 版本冲突；2) 现场 ES 版本可能是 7.x/8.x 混合，REST 契约比客户端 API 稳定；
 *              3) 运维希望同步进程是一个可独立启停、依赖极少的 jar。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.es;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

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
import java.util.concurrent.TimeUnit;

/**
 * ES REST 客户端（线程安全：无共享可变状态，连接按请求创建）。
 */
public final class EsHttpClient {

    private static final Logger LOG = LoggerFactory.getLogger(EsHttpClient.class);

    /** 单条 bulk 动作。 */
    public static final class BulkItem {
        private final String index;
        private final String id;
        private final Long version;
        private final String source;
        private final boolean delete;

        public BulkItem(String index, String id, Long version, String source, boolean delete) {
            this.index = index;
            this.id = id;
            this.version = version;
            this.source = source;
            this.delete = delete;
        }

        public String id() {
            return id;
        }
    }

    /** bulk 结果：成功的 id 与被拒绝的条目（永久失败）。 */
    public static final class BulkResult {
        private final int succeeded;
        private final List<String> rejectedIds;
        private final List<String> errors;

        BulkResult(int succeeded, List<String> rejectedIds, List<String> errors) {
            this.succeeded = succeeded;
            this.rejectedIds = rejectedIds;
            this.errors = errors;
        }

        public int succeeded() {
            return succeeded;
        }

        public List<String> rejectedIds() {
            return rejectedIds;
        }

        public List<String> errors() {
            return errors;
        }
    }

    private final String baseUrl;
    private final String authHeader;
    private final int connectTimeoutMs;
    private final int readTimeoutMs;
    private final ObjectMapper mapper = Json.mapper();

    public EsHttpClient(String baseUrl, String username, String password, int connectTimeoutMs, int readTimeoutMs) {
        this.baseUrl = baseUrl.endsWith("/") ? baseUrl.substring(0, baseUrl.length() - 1) : baseUrl;
        this.authHeader = username == null || username.isEmpty() ? null
                : "Basic " + Base64.getEncoder().encodeToString(
                        (username + ":" + (password == null ? "" : password)).getBytes(StandardCharsets.UTF_8));
        this.connectTimeoutMs = connectTimeoutMs;
        this.readTimeoutMs = readTimeoutMs;
    }

    /** 集群信息，用于启动自检。 */
    public JsonNode info() throws IOException {
        return request("GET", "/", null);
    }

    /** 集群健康状态。 */
    public JsonNode health() throws IOException {
        return request("GET", "/_cluster/health", null);
    }

    /** 索引是否存在。 */
    public boolean indexExists(String index) throws IOException {
        Response response = execute("HEAD", "/" + index, null);
        if (response.status == 200) {
            return true;
        }
        if (response.status == 404) {
            return false;
        }
        throw new IOException("查询索引是否存在失败: " + index + " HTTP " + response.status);
    }

    /** 幂等创建索引（已存在返回 false）。 */
    public boolean createIndex(String index, String body) throws IOException {
        Response response = execute("PUT", "/" + index, body);
        if (response.status == 200) {
            return true;
        }
        if (response.status == 400 && response.body.contains("resource_already_exists_exception")) {
            return false;
        }
        throw new IOException("创建索引失败: " + index + " HTTP " + response.status + " " + truncate(response.body));
    }

    /** 幂等写入索引模板。 */
    public void putTemplate(String name, String body) throws IOException {
        Response response = execute("PUT", "/_template/" + name, body);
        if (response.status != 200) {
            throw new IOException("写入索引模板失败: " + name + " HTTP " + response.status + " " + truncate(response.body));
        }
    }

    /** 写入别名指向。 */
    public void putAlias(String index, String alias) throws IOException {
        ObjectNode body = mapper.createObjectNode();
        ArrayNode actions = body.putArray("actions");
        actions.addObject().putObject("add").put("index", index).put("alias", alias);
        updateAliases(body.toString(), index + " -> " + alias);
    }

    /** 摘除别名指向（别名本就不存在时 ES 会返回 404，调用方按幂等处理）。 */
    public boolean removeAlias(String index, String alias) throws IOException {
        ObjectNode body = mapper.createObjectNode();
        ArrayNode actions = body.putArray("actions");
        actions.addObject().putObject("remove").put("index", index).put("alias", alias);
        Response response = execute("POST", "/_aliases", body.toString());
        if (response.status == 200) {
            return true;
        }
        if (response.status == 404) {
            return false;
        }
        throw new IOException("摘除别名失败: " + index + " -> " + alias + " HTTP " + response.status);
    }

    private void updateAliases(String body, String description) throws IOException {
        Response response = execute("POST", "/_aliases", body);
        if (response.status != 200) {
            throw new IOException("设置别名失败: " + description + " HTTP " + response.status + " " + truncate(response.body));
        }
    }

    /**
     * 原子应用一组别名动作（一次 _aliases 调用内完成「摘旧 + 挂新」，避免写别名短暂缺失）。
     *
     * @param body 形如 {"actions":[...]} 的请求体
     */
    public void applyAliases(String body, String description) throws IOException {
        updateAliases(body, description);
    }

    /** 文档计数（支持 query）。 */
    public long count(String index, String queryJson) throws IOException {
        String body = queryJson == null ? null : "{\"query\":" + queryJson + "}";
        JsonNode node = request("POST", "/" + index + "/_count", body);
        return node.path("count").asLong(0);
    }

    /** 查询。 */
    public JsonNode search(String index, String body) throws IOException {
        return request("POST", "/" + index + "/_search", body);
    }

    /**
     * 强制刷新索引，让刚写入的文档立即可见。
     *
     * <p>索引模板把 refresh_interval 设为 5s（批量写入优先吞吐）。回灌/补写结束后若立刻
     * 做计数核对，不刷新就会读到 0，容易被误判成「一条都没写进去」。</p>
     */
    public void refresh(String index) throws IOException {
        request("POST", "/" + index + "/_refresh", null);
    }

    /**
     * 批量写入。
     *
     * <p>逐条检查 {@code items[].status}：HTTP 200 不代表全部成功。可重试错误（429/5xx）
     * 做指数退避重试；版本冲突 409 视为成功（说明已有更新版本写入）；其余 4xx 视为永久失败，
     * 由调用方落 DLQ，绝不静默丢弃。</p>
     *
     * @param items      待写条目
     * @param maxRetries 可重试错误的最大重试次数
     */
    public BulkResult bulk(List<BulkItem> items, int maxRetries) throws IOException {
        if (items.isEmpty()) {
            return new BulkResult(0, new ArrayList<String>(), new ArrayList<String>());
        }
        List<BulkItem> pending = new ArrayList<BulkItem>(items);
        List<String> rejected = new ArrayList<String>();
        List<String> errors = new ArrayList<String>();
        int succeeded = 0;
        for (int attempt = 0; attempt <= maxRetries; attempt++) {
            if (pending.isEmpty()) {
                break;
            }
            List<BulkItem> retry = new ArrayList<BulkItem>();
            Response response = execute("POST", "/_bulk", buildBulkBody(pending));
            if (response.status == 429 || response.status >= 500) {
                // 整批被拒：全部重试
                retry.addAll(pending);
                LOG.warn("bulk 整批失败 HTTP {}，第 {} 次重试，条数 {}", response.status, attempt + 1, pending.size());
            } else if (response.status != 200) {
                throw new IOException("bulk 失败 HTTP " + response.status + " " + truncate(response.body));
            } else {
                JsonNode root = mapper.readTree(response.body);
                JsonNode itemNodes = root.path("items");
                boolean errorsFlag = root.path("errors").asBoolean(false);
                for (int i = 0; i < itemNodes.size() && i < pending.size(); i++) {
                    JsonNode item = itemNodes.get(i);
                    JsonNode action = item.elements().hasNext() ? item.elements().next() : item;
                    int status = action.path("status").asInt(0);
                    if (status >= 200 && status < 300) {
                        succeeded++;
                    } else if (status == 409) {
                        // 外部版本冲突：ES 已有更新数据，本次是过期事件，按成功处理
                        succeeded++;
                    } else if (status == 429 || status >= 500) {
                        retry.add(pending.get(i));
                    } else {
                        rejected.add(pending.get(i).id());
                        errors.add(pending.get(i).id() + ":" + status + ":"
                                + truncate(action.path("error").path("reason").asText("")));
                    }
                }
                if (!errorsFlag && retry.isEmpty()) {
                    // 本批全部落地：必须清空 pending，否则收尾段会把已成功的条目误判为「重试耗尽」
                    pending = retry;
                    break;
                }
            }
            pending = retry;
            if (!pending.isEmpty() && attempt < maxRetries) {
                sleep(backoffMs(attempt));
            }
        }
        if (!pending.isEmpty()) {
            for (BulkItem item : pending) {
                rejected.add(item.id());
            }
            errors.add("bulk 重试 " + maxRetries + " 次后仍有 " + pending.size() + " 条失败");
        }
        return new BulkResult(succeeded, rejected, errors);
    }

    private String buildBulkBody(List<BulkItem> items) {
        StringBuilder sb = new StringBuilder(items.size() * 256);
        for (BulkItem item : items) {
            ObjectNode meta = mapper.createObjectNode();
            String action = item.delete ? "delete" : "index";
            ObjectNode detail = meta.putObject(action);
            detail.put("_index", item.index);
            detail.put("_id", item.id);
            if (item.version != null) {
                detail.put("version", item.version.longValue());
                detail.put("version_type", "external_gte");
            }
            sb.append(meta.toString()).append('\n');
            if (!item.delete) {
                sb.append(item.source).append('\n');
            }
        }
        return sb.toString();
    }

    private JsonNode request(String method, String path, String body) throws IOException {
        Response response = execute(method, path, body);
        if (response.status < 200 || response.status >= 300) {
            throw new IOException(method + " " + path + " 失败 HTTP " + response.status + " " + truncate(response.body));
        }
        return response.body == null || response.body.isEmpty()
                ? mapper.createObjectNode() : mapper.readTree(response.body);
    }

    private Response execute(String method, String path, String body) throws IOException {
        HttpURLConnection connection = null;
        try {
            URL url = new URL(baseUrl + path);
            connection = (HttpURLConnection) url.openConnection();
            connection.setRequestMethod(method);
            connection.setConnectTimeout(connectTimeoutMs);
            connection.setReadTimeout(readTimeoutMs);
            connection.setRequestProperty("Content-Type", "application/json; charset=UTF-8");
            if (authHeader != null) {
                connection.setRequestProperty("Authorization", authHeader);
            }
            if (body != null) {
                connection.setDoOutput(true);
                byte[] payload = body.getBytes(StandardCharsets.UTF_8);
                connection.setFixedLengthStreamingMode(payload.length);
                try (OutputStream out = connection.getOutputStream()) {
                    out.write(payload);
                }
            }
            int status = connection.getResponseCode();
            InputStream stream = status >= 400 ? connection.getErrorStream() : connection.getInputStream();
            String responseBody = stream == null ? "" : readAll(stream);
            return new Response(status, responseBody);
        } finally {
            if (connection != null) {
                connection.disconnect();
            }
        }
    }

    private String readAll(InputStream stream) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buffer = new byte[8192];
        int read;
        while ((read = stream.read(buffer)) != -1) {
            out.write(buffer, 0, read);
        }
        return new String(out.toByteArray(), StandardCharsets.UTF_8);
    }

    private long backoffMs(int attempt) {
        return Math.min(8000L, 200L * (1L << Math.min(attempt, 5)));
    }

    private void sleep(long millis) {
        try {
            TimeUnit.MILLISECONDS.sleep(millis);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    private String truncate(String text) {
        if (text == null) {
            return "";
        }
        return text.length() > 500 ? text.substring(0, 500) + "..." : text;
    }

    private static final class Response {
        private final int status;
        private final String body;

        Response(int status, String body) {
            this.status = status;
            this.body = body;
        }
    }
}

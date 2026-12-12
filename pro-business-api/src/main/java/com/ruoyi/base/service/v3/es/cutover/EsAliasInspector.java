package com.ruoyi.base.service.v3.es.cutover;

import org.elasticsearch.client.Request;
import org.elasticsearch.client.Response;
import org.elasticsearch.client.RestHighLevelClient;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

import java.io.InputStream;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * 用低层 REST 读别名与索引状态。
 *
 * <p>不用 HLRC 的 {@code GetAliasRequest}：它把响应解析成内部结构，
 * 而这里只需要"别名指向哪几个索引"这一件事；低层请求的响应体可以直接进日志，
 * 事故复盘时能对上 ES 的原始返回。
 */
public class EsAliasInspector implements AliasInspector {

    private static final Logger log = LoggerFactory.getLogger(EsAliasInspector.class);
    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final RestHighLevelClient client;

    public EsAliasInspector(RestHighLevelClient client) {
        this.client = client;
    }

    @Override
    public List<String> indicesOf(String alias) {
        try {
            Response response = client.getLowLevelClient().performRequest(
                    new Request("GET", "/_alias/" + alias));
            try (InputStream in = response.getEntity().getContent()) {
                JsonNode root = MAPPER.readTree(in);
                List<String> indices = new ArrayList<String>();
                root.propertyNames().forEach(indices::add);
                indices.sort(String::compareTo);
                return indices;
            }
        } catch (Exception ex) {
            // 别名不存在是正常状态（首次切换前），不当异常处理；其余错误必须抛出，
            // 否则"读不到现状"会被当成"别名没指向任何索引"，进而做出错误决策。
            String message = ex.getMessage() == null ? "" : ex.getMessage();
            if (message.contains("404")) {
                return List.of();
            }
            throw new IllegalStateException("读取别名 " + alias + " 失败: " + message, ex);
        }
    }

    @Override
    public boolean exists(String index) {
        try {
            Response response = client.getLowLevelClient().performRequest(
                    new Request("HEAD", "/" + index));
            return response.getStatusLine().getStatusCode() == 200;
        } catch (Exception ex) {
            log.debug("[ES切换] 索引 {} 探测失败（按不存在处理）: {}", index, ex.toString());
            return false;
        }
    }

    /** 供测试与日志使用：把别名状态渲染成一行。 */
    public static String describe(Map<String, List<String>> aliases) {
        StringBuilder sb = new StringBuilder();
        aliases.forEach((alias, indices) -> sb.append(alias).append("->").append(indices).append(';'));
        return sb.toString();
    }
}

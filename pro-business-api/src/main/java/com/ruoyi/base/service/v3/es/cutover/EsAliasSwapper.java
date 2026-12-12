package com.ruoyi.base.service.v3.es.cutover;

import org.elasticsearch.client.Request;
import org.elasticsearch.client.Response;
import org.elasticsearch.client.RestHighLevelClient;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import tools.jackson.databind.ObjectMapper;

import java.util.Map;

/**
 * 用低层 REST 客户端发一次 {@code POST /_aliases}。
 *
 * <p>为什么用低层而不是 HLRC 的 {@code IndicesAliasesRequest}：后者会按它的内部结构重组
 * 请求体，测试里就断言不到"请求体到底长什么样"。切换这种一次性动作，
 * 请求体必须肉眼可读、可回放（出问题时能直接把 JSON 贴给 ES 复现）。
 */
public class EsAliasSwapper implements CutoverService.AliasSwapper {

    private static final Logger log = LoggerFactory.getLogger(EsAliasSwapper.class);
    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final RestHighLevelClient client;

    public EsAliasSwapper(RestHighLevelClient client) {
        this.client = client;
    }

    @Override
    public void swap(Map<String, Object> body) {
        String json = MAPPER.writeValueAsString(body);
        try {
            Request request = new Request("POST", "/_aliases");
            request.setJsonEntity(json);
            Response response = client.getLowLevelClient().performRequest(request);
            log.info("[ES切换] _aliases 完成 status={} body={}", response.getStatusLine().getStatusCode(), json);
        } catch (Exception e) {
            // 切换失败必须原样抛出：调用方要拿到失败，而不是一个"成功"的 200
            throw new IllegalStateException("别名切换失败: " + e.getMessage() + "，请求体=" + json, e);
        }
    }
}

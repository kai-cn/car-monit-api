package com.ruoyi.mq.config;

import co.elastic.clients.elasticsearch.ElasticsearchClient;
import org.elasticsearch.client.RestClient;

import java.io.IOException;

/**
 * ES 9.x 客户端封装：同时持有官方 Java API Client 与低层 RestClient（9.5.7）。
 *
 * <p>低层客户端保留 {@link #getLowLevelClient()} 兼容入口，供索引模板/别名/ILM 等
 * 需要原样透传请求体的调用使用；业务查询与写入统一走 Java API Client。</p>
 */
public class EsClient implements AutoCloseable {

    private final ElasticsearchClient client;
    private final RestClient restClient;

    public EsClient(ElasticsearchClient client, RestClient restClient) {
        this.client = client;
        this.restClient = restClient;
    }

    /** 官方 Java API Client（9.5.7）。 */
    public ElasticsearchClient client() {
        return client;
    }

    /** 低层 RestClient（9.5.7）。 */
    public RestClient restClient() {
        return restClient;
    }

    /** 兼容历史调用点：低层请求仍通过该方法获取 RestClient。 */
    public RestClient getLowLevelClient() {
        return restClient;
    }

    /** 连接探测，失败不抛异常。 */
    public boolean ping() {
        try {
            return client.ping().value();
        } catch (Exception e) {
            return false;
        }
    }

    @Override
    public void close() throws IOException {
        restClient.close();
    }
}

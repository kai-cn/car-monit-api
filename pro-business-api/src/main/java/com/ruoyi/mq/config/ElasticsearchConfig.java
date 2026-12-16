package com.ruoyi.mq.config;

import co.elastic.clients.elasticsearch.ElasticsearchClient;
import co.elastic.clients.json.jackson.JacksonJsonpMapper;
import co.elastic.clients.transport.rest_client.RestClientTransport;
import lombok.Data;
import lombok.extern.slf4j.Slf4j;
import org.apache.http.Header;
import org.apache.http.HttpHost;
import org.apache.http.message.BasicHeader;
import org.elasticsearch.client.RestClient;
import org.elasticsearch.client.RestClientBuilder;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import java.nio.charset.StandardCharsets;
import java.util.Base64;

/**
 * Elasticsearch 9.x 客户端配置（官方 Java API Client + 同版本低层 RestClient）。
 */
@Slf4j
@Data
@Configuration
@ConfigurationProperties(prefix = "elasticsearch")
public class ElasticsearchConfig {

    /** ES主机地址 */
    private String host = "localhost";

    /** ES端口 */
    private int port = 9200;

    /** 连接协议（http/https） */
    private String scheme = "http";

    /** 用户名（可选） */
    private String username;

    /** 密码（可选） */
    private String password;

    /** 连接超时时间（毫秒） */
    private int connectionTimeout = 30000;

    /** Socket超时时间（毫秒） */
    private int socketTimeout = 30000;

    @Bean(destroyMethod = "close")
    public EsClient esClient() {
        log.info("[ES配置] 初始化 ES 9.x 客户端, host={}, port={}, scheme={}", host, port, scheme);

        RestClientBuilder builder = RestClient.builder(new HttpHost(host, port, scheme))
                .setRequestConfigCallback(requestConfigBuilder ->
                        requestConfigBuilder
                                .setConnectTimeout(connectionTimeout)
                                .setSocketTimeout(socketTimeout));

        if (username != null && !username.isEmpty()) {
            String token = Base64.getEncoder().encodeToString(
                    (username + ":" + (password == null ? "" : password)).getBytes(StandardCharsets.UTF_8));
            builder.setDefaultHeaders(new Header[]{new BasicHeader("Authorization", "Basic " + token)});
        }

        RestClient restClient = builder.build();
        RestClientTransport transport = new RestClientTransport(restClient, new JacksonJsonpMapper());
        ElasticsearchClient client = new ElasticsearchClient(transport);
        EsClient esClient = new EsClient(client, restClient);

        if (esClient.ping()) {
            log.info("[ES配置] ES 客户端连接成功");
        } else {
            log.warn("[ES配置] ES 连接测试失败（启动后仍会按调用重试）");
        }
        return esClient;
    }
}

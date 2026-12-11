package com.ruoyi;

import org.junit.jupiter.api.Test;
import org.mockito.Mockito;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;

import javax.sql.DataSource;

/**
 * 上下文冒烟：只验证 Bean 定义能装配完成，不连任何外部基础设施。
 * DataSource 用 mock 顶替，避免 Druid/dynamic-datasource 在启动时建物理连接。
 */
@SpringBootTest(
        webEnvironment = SpringBootTest.WebEnvironment.NONE,
        properties = {
                "rocketmq.name-server=127.0.0.1:9876",
                "spring.kafka.bootstrap-servers=127.0.0.1:9092",
                "rocketmq.producer.group=ctx-smoke",
                "spring.autoconfigure.exclude="
                        + "com.baomidou.dynamic.datasource.spring.boot.autoconfigure.DynamicDataSourceAutoConfiguration,"
                        + "org.springframework.boot.jdbc.autoconfigure.DataSourceAutoConfiguration,"
                        + "org.springframework.boot.jdbc.autoconfigure.DataSourceInitializationAutoConfiguration,"
                        + "org.springframework.boot.data.redis.autoconfigure.RedisAutoConfiguration,"
                        + "org.springframework.boot.data.redis.autoconfigure.RedisRepositoriesAutoConfiguration,"
                        + "com.dtflys.forest.autoconfigure.ForestAutoConfiguration"
        })
class ContextSmokeTest {

    @TestConfiguration
    static class StubDataSourceConfig {
        @Bean
        @Primary
        DataSource dataSource() {
            return Mockito.mock(DataSource.class);
        }
    }

    @Test
    void contextLoads() {
        // 空方法：上下文起不来即失败
    }
}

/*
 * @description 验证 MyBatis-Plus GlobalConfig 实际装配的是统一雪花 IdentifierGenerator（而非 MP 默认
 *              2010 epoch 生成器），防止自定义 Bean 未生效导致主键口径不一致。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage mvn -pl pro-business-api -am test -Dtest=SnowflakeMybatisPlusWiringTest（需 JDK 21）
 * @dependencies JUnit 5 / AssertJ / spring-boot-starter-test / mybatis-plus-spring-boot4-starter。
 */
package com.ruoyi.base.config;

import com.baomidou.mybatisplus.core.toolkit.GlobalConfigUtils;
import org.apache.ibatis.session.SqlSessionFactory;
import org.junit.jupiter.api.Test;
import org.mockito.Mockito;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;

import javax.sql.DataSource;

import static org.assertj.core.api.Assertions.assertThat;

@SpringBootTest(
        webEnvironment = SpringBootTest.WebEnvironment.NONE,
        properties = {
                "spring.kafka.bootstrap-servers=127.0.0.1:9092",
                "app.snowflake.worker-id=17",
                "app.snowflake.lease-dir=${java.io.tmpdir}/car-monit-snowflake-test-17",
                "spring.autoconfigure.exclude="
                        + "com.baomidou.dynamic.datasource.spring.boot.autoconfigure.DynamicDataSourceAutoConfiguration,"
                        + "org.springframework.boot.jdbc.autoconfigure.DataSourceAutoConfiguration,"
                        + "org.springframework.boot.jdbc.autoconfigure.DataSourceInitializationAutoConfiguration,"
                        + "org.springframework.boot.data.redis.autoconfigure.RedisAutoConfiguration,"
                        + "org.springframework.boot.data.redis.autoconfigure.RedisRepositoriesAutoConfiguration,"
                        + "com.dtflys.forest.autoconfigure.ForestAutoConfiguration"
        })
class SnowflakeMybatisPlusWiringTest {

    @TestConfiguration
    static class StubDataSourceConfig {
        @Bean
        @Primary
        DataSource dataSource() {
            return Mockito.mock(DataSource.class);
        }
    }

    @Autowired
    private SqlSessionFactory sqlSessionFactory;

    @Test
    void mybatisPlusGlobalConfigUsesLeafIdentifierGenerator() {
        Object generator = GlobalConfigUtils.getGlobalConfig(
                sqlSessionFactory.getConfiguration()).getIdentifierGenerator();
        assertThat(generator).isInstanceOf(LeafIdentifierGenerator.class);
        LeafIdentifierGenerator leaf = (LeafIdentifierGenerator) generator;
        assertThat(leaf.generator().getWorkerId()).isEqualTo(17);
        assertThat(leaf.lease().backend()).isEqualTo("static");
        long id = leaf.nextId(new Object()).longValue();
        assertThat(leaf.generator().decode(id).workerId()).isEqualTo(17);
    }
}

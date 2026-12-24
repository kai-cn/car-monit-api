/*
 * @description MyBatis-Plus 雪花主键配置单测：显式 worker_id 生效、ID 布局为 2024 epoch + 10 位 worker，
 *              生产模式禁止文件租约，启动期时钟回拨 fail-fast。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage mvn -pl pro-business-api -am test -Dtest=SnowflakeIdConfigTest（需 JDK 21）
 * @dependencies JUnit 5 / AssertJ / spring-test / spring-beans。
 */
package com.ruoyi.base.config;

import com.baomidou.mybatisplus.core.incrementer.IdentifierGenerator;
import com.ruoyi.common.id.SnowflakeIdGenerator;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.beans.factory.support.StaticListableBeanFactory;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.mock.env.MockEnvironment;

import java.nio.file.Files;
import java.nio.file.Path;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class SnowflakeIdConfigTest {

    private static ObjectProvider<StringRedisTemplate> noRedis() {
        return new StaticListableBeanFactory().getBeanProvider(StringRedisTemplate.class);
    }

    @Test
    void explicitWorkerIdProducesUnifiedLayout(@TempDir Path tmp) {
        MockEnvironment env = new MockEnvironment();
        env.setProperty("app.snowflake.worker-id", "42");
        env.setProperty("app.snowflake.lease-backend", "file");
        env.setProperty("app.snowflake.lease-dir", tmp.toString());

        IdentifierGenerator bean = new SnowflakeIdConfig().identifierGenerator(env, noRedis());
        try {
            assertThat(bean).isInstanceOf(LeafIdentifierGenerator.class);
            LeafIdentifierGenerator leaf = (LeafIdentifierGenerator) bean;
            long value = leaf.nextId(new Object()).longValue();
            SnowflakeIdGenerator.Decoded decoded = leaf.generator().decode(value);
            assertThat(decoded.workerId()).isEqualTo(42);
            assertThat(decoded.timestampMs()).isGreaterThan(SnowflakeIdGenerator.EPOCH_MS);
            assertThat(leaf.lease().backend()).isEqualTo("static");
        } finally {
            ((LeafIdentifierGenerator) bean).close();
        }
    }

    @Test
    void productionForbidsFileLeaseWithoutWorkerId(@TempDir Path tmp) {
        MockEnvironment env = new MockEnvironment();
        env.setProperty("CAR_MONIT_RUNTIME", "prod");
        env.setProperty("app.snowflake.lease-backend", "file");
        env.setProperty("app.snowflake.lease-dir", tmp.toString());

        assertThatThrownBy(() -> new SnowflakeIdConfig().identifierGenerator(env, noRedis()))
                .isInstanceOf(IllegalStateException.class)
                .hasMessageContaining("生产环境禁止本机文件租约");
    }

    @Test
    void startupClockBackwardsBeyondToleranceRefusesStart(@TempDir Path tmp) {
        long future = System.currentTimeMillis() + 60_000L;
        try {
            Files.writeString(tmp.resolve("worker-0007.state"), Long.toString(future));
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
        MockEnvironment env = new MockEnvironment();
        env.setProperty("app.snowflake.worker-id", "7");
        env.setProperty("app.snowflake.lease-dir", tmp.toString());
        env.setProperty("app.snowflake.max-backwards-ms", "5");

        assertThatThrownBy(() -> new SnowflakeIdConfig().identifierGenerator(env, noRedis()))
                .isInstanceOf(SnowflakeIdGenerator.ClockBackwardsException.class)
                .hasMessageContaining("启动时检测到时钟回拨");
    }
}

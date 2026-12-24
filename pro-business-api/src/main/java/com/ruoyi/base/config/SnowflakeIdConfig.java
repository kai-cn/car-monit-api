/*
 * @description 统一 ID 规范（18 号文档 §4.1）：注册 MyBatis-Plus IdentifierGenerator Bean，
 *              使 IdType.ASSIGN_ID 使用 2024 epoch + 10 位 worker_id + 12 位序列的 Leaf-snowflake；
 *              启动时按配置获取 worker_id 租约（显式配置 / 文件锁 / Redis）并做时钟回拨检测。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage 自动生效；通过环境变量配置：CAR_MONIT_SNOWFLAKE_WORKER_ID（0..1023）、
 *        CAR_MONIT_SNOWFLAKE_LEASE_BACKEND（auto/file/redis）、CAR_MONIT_SNOWFLAKE_LEASE_DIR、
 *        CAR_MONIT_SNOWFLAKE_LEASE_TTL_MS、CAR_MONIT_SNOWFLAKE_MAX_BACKWARDS_MS。
 *        生产模式（CAR_MONIT_RUNTIME=prod 或 isLocalhost=prod）禁止 file 租约。
 * @dependencies pro-base-common 的 com.ruoyi.common.id.*、spring-data-redis、mybatis-plus-core。
 */
package com.ruoyi.base.config;

import com.baomidou.mybatisplus.core.incrementer.IdentifierGenerator;
import com.ruoyi.common.id.SnowflakeIdGenerator;
import com.ruoyi.common.id.WorkerIdLease;
import com.ruoyi.common.id.WorkerIdLeaseFactory;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.env.Environment;
import org.springframework.data.redis.core.StringRedisTemplate;

import java.nio.file.Path;
import java.util.Locale;

/**
 * 雪花主键与 worker_id 租约配置。
 */
@Slf4j
@Configuration(proxyBeanMethods = false)
public class SnowflakeIdConfig {

    /** last_timestamp 持久化节流间隔（毫秒），与 Python 实现保持一致。 */
    private static final long STATE_SYNC_INTERVAL_MS = 1000L;

    @Bean(destroyMethod = "close")
    public IdentifierGenerator identifierGenerator(Environment environment,
                                                   ObjectProvider<StringRedisTemplate> redisTemplateProvider) {
        String explicitWorkerId = text(environment.getProperty("app.snowflake.worker-id"));
        String backend = text(environment.getProperty("app.snowflake.lease-backend", "auto"));
        String leaseDirText = text(environment.getProperty("app.snowflake.lease-dir"));
        if (leaseDirText.isEmpty()) {
            leaseDirText = Path.of(System.getProperty("java.io.tmpdir"), "car-monit-snowflake-leases").toString();
        }
        long ttlMs = longProperty(environment, "app.snowflake.lease-ttl-ms", 30_000L);
        int maxBackwardsMs = intProperty(
                environment, "app.snowflake.max-backwards-ms", SnowflakeIdGenerator.DEFAULT_MAX_BACKWARDS_MS);
        if (maxBackwardsMs < 0) {
            throw new IllegalStateException("app.snowflake.max-backwards-ms 不能为负");
        }
        boolean production = isProduction(environment);
        StringRedisTemplate redisTemplate = redisTemplateProvider.getIfAvailable();
        String resolvedBackend = resolveBackend(backend, environment, redisTemplate);

        WorkerIdLease lease = WorkerIdLeaseFactory.acquire(
                explicitWorkerId, resolvedBackend, Path.of(leaseDirText), ttlMs,
                production, redisTemplate, 0, STATE_SYNC_INTERVAL_MS);
        try {
            long now = System.currentTimeMillis();
            long lastTs = lease.lastTimestampMs();
            if (lastTs > now) {
                long diff = lastTs - now;
                if (diff > maxBackwardsMs) {
                    throw new SnowflakeIdGenerator.ClockBackwardsException(
                            "启动时检测到时钟回拨 " + diff + " ms（持久化时间戳 " + lastTs
                                    + " > 当前时间 " + now + "，worker_id=" + lease.workerId()
                                    + "）：拒绝启动以避免生成重复 ID，请校准系统时钟后重试");
                }
                log.warn("snowflake startup clock backwards {} ms within tolerance={} ms (worker_id={})",
                        diff, maxBackwardsMs, lease.workerId());
            }
            SnowflakeIdGenerator generator = new SnowflakeIdGenerator(
                    lease.workerId(), SnowflakeIdGenerator.EPOCH_MS, maxBackwardsMs,
                    System::currentTimeMillis, lastTs, lease::saveLastTimestamp);
            log.info("snowflake ready: worker_id={} backend={} epoch_ms={} max_backwards_ms={}",
                    lease.workerId(), lease.backend(), SnowflakeIdGenerator.EPOCH_MS, maxBackwardsMs);
            return new LeafIdentifierGenerator(generator, lease);
        } catch (RuntimeException e) {
            lease.close();
            throw e;
        }
    }

    /**
     * auto：Redis 显式配置（CAR_MONIT_REDIS_URL / SPRING_DATA_REDIS_HOST）且存在
     * StringRedisTemplate 时走 Redis 租约，否则走本机文件锁（开发/单机）。
     */
    private static String resolveBackend(String backend,
                                        Environment environment,
                                        StringRedisTemplate redisTemplate) {
        String normalized = backend.isEmpty() ? "auto" : backend.toLowerCase(Locale.ROOT);
        if (!"auto".equals(normalized)) {
            return normalized;
        }
        boolean redisConfigured = environment.containsProperty("CAR_MONIT_REDIS_URL")
                || environment.containsProperty("SPRING_DATA_REDIS_HOST")
                || environment.containsProperty("SPRING_DATA_REDIS_PORT");
        return (redisConfigured && redisTemplate != null) ? "redis" : "file";
    }

    private static boolean isProduction(Environment environment) {
        String runtime = text(environment.getProperty("CAR_MONIT_RUNTIME")).toLowerCase(Locale.ROOT);
        if ("prod".equals(runtime) || "production".equals(runtime) || "strict".equals(runtime)) {
            return true;
        }
        return "prod".equalsIgnoreCase(text(environment.getProperty("isLocalhost")));
    }

    private static String text(String value) {
        return value == null ? "" : value.trim();
    }

    private static long longProperty(Environment environment, String key, long defaultValue) {
        String raw = text(environment.getProperty(key));
        if (raw.isEmpty()) {
            return defaultValue;
        }
        try {
            return Long.parseLong(raw);
        } catch (NumberFormatException e) {
            throw new IllegalStateException(key + "=" + raw + " 不是整数", e);
        }
    }

    private static int intProperty(Environment environment, String key, int defaultValue) {
        String raw = text(environment.getProperty(key));
        if (raw.isEmpty()) {
            return defaultValue;
        }
        try {
            return Integer.parseInt(raw);
        } catch (NumberFormatException e) {
            throw new IllegalStateException(key + "=" + raw + " 不是整数", e);
        }
    }
}

/*
 * @description Redis worker_id 租约（Leaf-snowflake 用 ZK 分配 workerId 的等价实现）：
 *              SET NX PX 抢占 + daemon 心跳线程 Lua 原子续约 + 释放脚本 + 崩溃后 TTL 自动回收；
 *              last_timestamp 存独立 key（不设 TTL），重启时读取用于时钟回拨检测。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage RedisWorkerIdLease.acquire(stringRedisTemplate, start, ttlMs, syncIntervalMs)
 * @dependencies spring-data-redis（StringRedisTemplate）、JDK 标准库。
 */
package com.ruoyi.common.id;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.data.redis.core.script.DefaultRedisScript;

import java.net.InetAddress;
import java.time.Duration;
import java.util.Collections;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

/**
 * 多副本 Redis 租约。短暂网络抖动不立即失效，超过 TTL 未续约成功才标记失效（弱依赖）。
 */
public final class RedisWorkerIdLease extends AbstractWorkerIdLease {

    private static final Logger log = LoggerFactory.getLogger(RedisWorkerIdLease.class);
    private static final String KEY_PREFIX = "car-monit:snowflake";

    private static final DefaultRedisScript<Long> RENEW_SCRIPT = new DefaultRedisScript<>(
            "if redis.call('get', KEYS[1]) == ARGV[1] then "
                    + "return redis.call('pexpire', KEYS[1], ARGV[2]) else return 0 end",
            Long.class);
    private static final DefaultRedisScript<Long> RELEASE_SCRIPT = new DefaultRedisScript<>(
            "if redis.call('get', KEYS[1]) == ARGV[1] then "
                    + "return redis.call('del', KEYS[1]) else return 0 end",
            Long.class);

    private final StringRedisTemplate template;
    private final String token;
    private final String leaseKey;
    private final String stateKey;
    private final long ttlMs;
    private final ScheduledExecutorService heartbeat;
    private volatile long lastRenewOkNanos = System.nanoTime();

    private RedisWorkerIdLease(int workerId,
                               StringRedisTemplate template,
                               String token,
                               String leaseKey,
                               String stateKey,
                               long ttlMs,
                               long lastTimestampMs,
                               long syncIntervalMs) {
        super(workerId, "redis", null, lastTimestampMs, syncIntervalMs);
        this.template = template;
        this.token = token;
        this.leaseKey = leaseKey;
        this.stateKey = stateKey;
        this.ttlMs = Math.max(1000L, ttlMs);
        this.heartbeat = Executors.newSingleThreadScheduledExecutor(r -> {
            Thread t = new Thread(r, "snowflake-lease-heartbeat");
            t.setDaemon(true);
            return t;
        });
    }

    public static RedisWorkerIdLease acquire(StringRedisTemplate template, int start, long ttlMs, long syncIntervalMs) {
        if (template == null) {
            throw new IllegalStateException("Redis 租约需要 StringRedisTemplate（请启用 spring.data.redis 配置）");
        }
        long effectiveTtl = Math.max(1000L, ttlMs);
        String token = hostname() + ":" + ProcessHandle.current().pid() + ":" + UUID.randomUUID();
        int max = SnowflakeIdGenerator.MAX_WORKER_ID;
        int normalizedStart = Math.floorMod(start, max + 1);
        for (int offset = 0; offset <= max; offset++) {
            int workerId = (normalizedStart + offset) % (max + 1);
            String leaseKey = KEY_PREFIX + ":worker:" + workerId;
            Boolean acquired;
            try {
                acquired = template.opsForValue().setIfAbsent(leaseKey, token, Duration.ofMillis(effectiveTtl));
            } catch (RuntimeException e) {
                throw new IllegalStateException("Redis 租约获取失败（" + leaseKey + "）: " + e.getMessage(), e);
            }
            if (!Boolean.TRUE.equals(acquired)) {
                continue;
            }
            String stateKey = leaseKey + ":last_ts";
            long lastTs = 0L;
            try {
                String raw = template.opsForValue().get(stateKey);
                if (raw != null && !raw.isBlank()) {
                    lastTs = Math.max(0L, Long.parseLong(raw.trim()));
                }
            } catch (RuntimeException e) {
                log.warn("snowflake redis last_ts read failed ({}): {}", stateKey, e.getMessage());
            }
            RedisWorkerIdLease lease = new RedisWorkerIdLease(
                    workerId, template, token, leaseKey, stateKey, effectiveTtl, lastTs, syncIntervalMs);
            lease.startHeartbeat();
            log.info("snowflake redis lease acquired: worker_id={} ttl_ms={}", workerId, effectiveTtl);
            return lease;
        }
        throw new IllegalStateException(
                "没有可用 worker_id：Redis 中 0.." + max + " 全部被占用，请检查是否有僵尸租约");
    }

    private static String hostname() {
        try {
            return InetAddress.getLocalHost().getHostName();
        } catch (Exception e) {
            return "unknown-host";
        }
    }

    private void startHeartbeat() {
        long intervalMs = Math.max(200L, ttlMs / 3L);
        heartbeat.scheduleAtFixedRate(() -> {
            if (!renew()) {
                // 租约失效后停止心跳；下一次发号由调用方检测 alive()/renew 拦截
            }
        }, intervalMs, intervalMs, TimeUnit.MILLISECONDS);
    }

    /**
     * 原子续约；返回租约是否仍归本进程。短暂网络抖动时继续尝试，超过 TTL 才判失效。
     */
    public boolean renew() {
        if (!alive()) {
            return false;
        }
        try {
            Long renewed = template.execute(
                    RENEW_SCRIPT, Collections.singletonList(leaseKey), token, Long.toString(ttlMs));
            if (renewed != null && renewed > 0L) {
                lastRenewOkNanos = System.nanoTime();
                return true;
            }
        } catch (RuntimeException e) {
            long elapsedMs = (System.nanoTime() - lastRenewOkNanos) / 1_000_000L;
            log.warn("snowflake lease renew failed (worker_id={}, {}ms since last ok): {}",
                    workerId(), elapsedMs, e.getMessage());
            if (elapsedMs >= ttlMs) {
                markLost();
                log.error("snowflake worker lease lost after {}ms without renew (worker_id={})",
                        elapsedMs, workerId());
                return false;
            }
            return true;
        }
        markLost();
        log.error("snowflake worker lease no longer owned (worker_id={} key={})", workerId(), leaseKey);
        return false;
    }

    @Override
    protected void writeState(long value) {
        template.opsForValue().set(stateKey, Long.toString(value));
    }

    @Override
    public void close() {
        heartbeat.shutdownNow();
        super.close();
        try {
            template.execute(RELEASE_SCRIPT, Collections.singletonList(leaseKey), token);
        } catch (RuntimeException e) {
            log.warn("snowflake lease release failed (worker_id={} key={}): {}",
                    workerId(), leaseKey, e.getMessage());
        }
    }
}

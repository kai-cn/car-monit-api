/*
 * @description worker_id 租约工厂：按显式配置 / backend（file|redis）分配 worker_id；
 *              生产模式禁止本机文件租约（多副本会拿到同一 worker_id 导致同毫秒碰撞）。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage WorkerIdLeaseFactory.acquire(workerIdText, backend, leaseDir, ttlMs, production, redisTemplate, start, syncIntervalMs)
 * @dependencies spring-data-redis（仅 redis backend 用到 StringRedisTemplate）、JDK 标准库。
 */
package com.ruoyi.common.id;

import org.springframework.data.redis.core.StringRedisTemplate;

import java.nio.file.Path;
import java.util.Locale;

/**
 * worker_id 租约统一入口。优先级与 Python 实现一致：
 * <ol>
 *   <li>显式 worker_id（StatefulSet 序号 / 部署注入）→ 静态租约；</li>
 *   <li>backend=redis → Redis 租约（需要 StringRedisTemplate）；</li>
 *   <li>backend=file → 本机文件锁；生产模式禁止 file（fail-closed）。</li>
 * </ol>
 */
public final class WorkerIdLeaseFactory {

    private WorkerIdLeaseFactory() {
    }

    /**
     * @param explicitWorkerId 显式 worker_id（可空/空白）
     * @param backend          file / redis（auto 由调用方解析后传入）
     * @param leaseDir         文件租约与状态目录
     * @param ttlMs            Redis 租约 TTL（毫秒）
     * @param production       是否生产模式（禁止 file 租约）
     * @param redisTemplate    Redis 模板（redis backend 必填）
     * @param start            起始扫描 worker_id
     * @param syncIntervalMs   last_timestamp 持久化节流间隔
     */
    public static WorkerIdLease acquire(String explicitWorkerId,
                                        String backend,
                                        Path leaseDir,
                                        long ttlMs,
                                        boolean production,
                                        StringRedisTemplate redisTemplate,
                                        int start,
                                        long syncIntervalMs) {
        String dir = leaseDir == null ? null : leaseDir.toString();
        if (explicitWorkerId != null && !explicitWorkerId.trim().isEmpty()) {
            int workerId;
            try {
                workerId = Integer.parseInt(explicitWorkerId.trim());
            } catch (NumberFormatException e) {
                throw new IllegalArgumentException(
                        "CAR_MONIT_SNOWFLAKE_WORKER_ID=" + explicitWorkerId
                                + " 不是 0.." + SnowflakeIdGenerator.MAX_WORKER_ID + " 的整数", e);
            }
            if (workerId < 0 || workerId > SnowflakeIdGenerator.MAX_WORKER_ID) {
                throw new IllegalArgumentException(
                        "worker_id 必须在 0.." + SnowflakeIdGenerator.MAX_WORKER_ID + " 之间，实际 " + workerId);
            }
            return StaticWorkerIdLease.acquire(workerId, leaseDir, syncIntervalMs);
        }
        String normalized = backend == null || backend.trim().isEmpty()
                ? "file" : backend.trim().toLowerCase(Locale.ROOT);
        if (!"file".equals(normalized) && !"redis".equals(normalized)) {
            throw new IllegalArgumentException(
                    "CAR_MONIT_SNOWFLAKE_LEASE_BACKEND=" + backend + " 不支持（可选 auto/file/redis）");
        }
        if (production && "file".equals(normalized)) {
            throw new IllegalStateException(
                    "生产环境禁止本机文件租约（多副本会拿到相同 worker_id 导致同毫秒碰撞）：请设置 "
                            + "CAR_MONIT_SNOWFLAKE_WORKER_ID（如 StatefulSet 序号）或将 "
                            + "CAR_MONIT_SNOWFLAKE_LEASE_BACKEND 设为 redis（并配置 spring.data.redis）");
        }
        if ("redis".equals(normalized)) {
            return RedisWorkerIdLease.acquire(redisTemplate, start, ttlMs, syncIntervalMs);
        }
        if (dir == null || dir.trim().isEmpty()) {
            throw new IllegalStateException("文件租约目录不能为空");
        }
        return FileWorkerIdLease.acquire(Path.of(dir), start, syncIntervalMs);
    }
}

/*
 * @description 静态 worker_id 租约：worker_id 由部署编排注入（如 StatefulSet 序号），
 *              仍尽量在 lease 目录持久化 last_timestamp 用于重启时钟回拨检测。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage StaticWorkerIdLease.acquire(workerId, stateDir, syncIntervalMs)
 * @dependencies 仅 JDK 标准库。
 */
package com.ruoyi.common.id;

import java.nio.file.Files;
import java.nio.file.Path;

/**
 * 显式 worker_id 租约。目录不可写时关闭持久化并继续工作（worker_id 唯一性由部署编排保证）。
 */
public final class StaticWorkerIdLease extends AbstractWorkerIdLease {

    private StaticWorkerIdLease(int workerId, Path statePath, long lastTimestampMs, long syncIntervalMs) {
        super(workerId, "static", statePath, lastTimestampMs, syncIntervalMs);
    }

    public static StaticWorkerIdLease acquire(int workerId, Path stateDir, long syncIntervalMs) {
        if (workerId < 0 || workerId > SnowflakeIdGenerator.MAX_WORKER_ID) {
            throw new IllegalArgumentException(
                    "worker_id 必须在 0.." + SnowflakeIdGenerator.MAX_WORKER_ID + " 之间，实际 " + workerId);
        }
        Path statePath = null;
        long lastTs = 0L;
        if (stateDir != null) {
            Path candidate = stateDir.resolve(String.format("worker-%04d.state", workerId));
            try {
                Files.createDirectories(stateDir);
                statePath = candidate;
                lastTs = readState(candidate);
            } catch (Exception ignored) {
                statePath = null;
                lastTs = 0L;
            }
        }
        return new StaticWorkerIdLease(workerId, statePath, lastTs, syncIntervalMs);
    }
}

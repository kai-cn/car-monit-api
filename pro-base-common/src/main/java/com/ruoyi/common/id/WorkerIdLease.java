/*
 * @description 统一 ID 规范 worker_id 租约接口：静态配置 / 本机文件锁 / Redis 三种实现共用。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage 由 WorkerIdLeaseFactory 创建；使用方在进程退出时调用 close() 释放租约并落盘 last_timestamp。
 * @dependencies 仅 JDK 标准库。
 */
package com.ruoyi.common.id;

/**
 * worker_id 租约（0..1023）。租约持有期间本进程独占该 worker_id，避免同毫秒 ID 碰撞。
 */
public interface WorkerIdLease extends AutoCloseable {

    /** 租约对应的 worker_id（0..1023）。 */
    int workerId();

    /** 租约后端：static / file / redis。 */
    String backend();

    /** 租约中持久化的上次逻辑时间戳（毫秒），用于重启时钟回拨检测。 */
    long lastTimestampMs();

    /** 节流持久化逻辑时间戳（发号回调中调用）。 */
    void saveLastTimestamp(long timestampMs);

    /** 租约是否仍归本进程所有（Redis 租约被抢占/过期后为 false）。 */
    boolean alive();

    /** 立即把当前逻辑时间戳刷入租约存储。 */
    void flushLastTimestamp();

    /** 释放租约（落盘 last_timestamp、停止心跳、解锁/删除 key）。 */
    @Override
    void close();
}

/*
 * @description worker_id 租约基类：统一节流持久化 last_timestamp 与释放流程，供静态/文件/Redis 租约复用。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage 子类实现 writeState(long)；基类负责线程安全的状态更新与节流落盘。
 * @dependencies 仅 JDK 标准库。
 */
package com.ruoyi.common.id;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;

/**
 * 租约基类。状态写入失败只记日志（由子类处理），不阻断发号。
 */
public abstract class AbstractWorkerIdLease implements WorkerIdLease {

    private final int workerId;
    private final String backend;
    private final Path statePath;
    private final long syncIntervalNanos;
    private final Object stateMonitor = new Object();

    private long persistedMs;
    private long lastSyncNanos;
    private volatile boolean released;
    private volatile boolean lost;

    protected AbstractWorkerIdLease(int workerId,
                                    String backend,
                                    Path statePath,
                                    long lastTimestampMs,
                                    long syncIntervalMs) {
        this.workerId = workerId;
        this.backend = backend;
        this.statePath = statePath;
        this.persistedMs = Math.max(0L, lastTimestampMs);
        this.syncIntervalNanos = Math.max(0L, syncIntervalMs) * 1_000_000L;
        this.lastSyncNanos = 0L;
    }

    @Override
    public final int workerId() {
        return workerId;
    }

    @Override
    public final String backend() {
        return backend;
    }

    protected final Path statePath() {
        return statePath;
    }

    @Override
    public final long lastTimestampMs() {
        synchronized (stateMonitor) {
            return persistedMs;
        }
    }

    protected final void markLost() {
        lost = true;
    }

    protected final boolean isReleased() {
        return released;
    }

    protected final boolean isLost() {
        return lost;
    }

    @Override
    public final boolean alive() {
        return !released && !lost;
    }

    @Override
    public final void saveLastTimestamp(long timestampMs) {
        long value;
        synchronized (stateMonitor) {
            if (timestampMs > persistedMs) {
                persistedMs = timestampMs;
            }
            if (released || lost) {
                return;
            }
            long now = System.nanoTime();
            if (lastSyncNanos != 0L && now - lastSyncNanos < syncIntervalNanos) {
                return;
            }
            lastSyncNanos = now;
            value = persistedMs;
        }
        try {
            writeState(value);
        } catch (RuntimeException e) {
            // 状态写入失败只告警；租约实现内部可记录更详细日志
        }
    }

    @Override
    public final void flushLastTimestamp() {
        writeState(lastTimestampMs());
    }

    /**
     * 写入持久化的 last_timestamp。默认实现写 statePath（有配置时）；Redis 租约覆盖。
     */
    protected void writeState(long value) {
        Path target = statePath;
        if (target == null) {
            return;
        }
        try {
            Path parent = target.toAbsolutePath().getParent();
            if (parent != null) {
                Files.createDirectories(parent);
            }
            Path tmp = target.resolveSibling(target.getFileName() + "." + ProcessHandle.current().pid() + ".tmp");
            Files.writeString(tmp, Long.toString(value), StandardCharsets.UTF_8);
            try {
                Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            } catch (AtomicMoveNotSupportedException e) {
                Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
            }
        } catch (IOException e) {
            throw new IllegalStateException("写入雪花状态文件失败: " + target, e);
        }
    }

    /** 读取状态文件里的 last_timestamp；缺失/损坏返回 0。 */
    protected static long readState(Path statePath) {
        if (statePath == null) {
            return 0L;
        }
        try {
            if (!Files.exists(statePath)) {
                return 0L;
            }
            String text = Files.readString(statePath, StandardCharsets.UTF_8).trim();
            if (text.isEmpty()) {
                return 0L;
            }
            long value = Long.parseLong(text);
            return Math.max(0L, value);
        } catch (IOException | NumberFormatException e) {
            return 0L;
        }
    }

    @Override
    public void close() {
        if (released) {
            return;
        }
        try {
            flushLastTimestamp();
        } catch (RuntimeException ignored) {
            // 停机尽力落盘
        }
        released = true;
    }
}

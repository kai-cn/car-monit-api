/*
 * @description 单机多进程 worker_id 文件锁租约：扫描 0..1023，对 worker-XXXX.lock 拿非阻塞独占
 *              FileLock；OS 在进程退出时自动释放锁，不存在僵尸租约。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage FileWorkerIdLease.acquire(leaseDir, startWorkerId, syncIntervalMs)
 * @dependencies 仅 JDK 标准库（java.nio.channels.FileChannel / FileLock）。
 */
package com.ruoyi.common.id;

import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.channels.OverlappingFileLockException;
import java.nio.file.Files;
import java.nio.file.Path;

/**
 * 本机文件锁租约（单宿主多进程；多副本 Pod 请用 Redis 租约或显式 worker_id）。
 */
public final class FileWorkerIdLease extends AbstractWorkerIdLease {

    private final RandomAccessFile lockFile;
    private final FileChannel channel;
    private final FileLock fileLock;

    private FileWorkerIdLease(int workerId,
                              Path statePath,
                              RandomAccessFile lockFile,
                              FileChannel channel,
                              FileLock fileLock,
                              long lastTimestampMs,
                              long syncIntervalMs) {
        super(workerId, "file", statePath, lastTimestampMs, syncIntervalMs);
        this.lockFile = lockFile;
        this.channel = channel;
        this.fileLock = fileLock;
    }

    public static FileWorkerIdLease acquire(Path leaseDir, int start, long syncIntervalMs) {
        if (leaseDir == null) {
            throw new IllegalArgumentException("leaseDir 不能为空");
        }
        try {
            Files.createDirectories(leaseDir);
        } catch (IOException e) {
            throw new IllegalStateException("无法创建雪花租约目录: " + leaseDir, e);
        }
        int max = SnowflakeIdGenerator.MAX_WORKER_ID;
        int normalizedStart = Math.floorMod(start, max + 1);
        for (int offset = 0; offset <= max; offset++) {
            int workerId = (normalizedStart + offset) % (max + 1);
            Path lockPath = leaseDir.resolve(String.format("worker-%04d.lock", workerId));
            RandomAccessFile raf = null;
            FileChannel channel = null;
            FileLock lock = null;
            try {
                raf = new RandomAccessFile(lockPath.toFile(), "rw");
                channel = raf.getChannel();
                try {
                    lock = channel.tryLock();
                } catch (OverlappingFileLockException alreadyHeldInThisJvm) {
                    // 同一 JVM 内已有线程/实例持有该文件锁：按"被占用"处理，继续扫描下一个 worker_id
                    lock = null;
                }
                if (lock == null) {
                    closeQuietly(channel, raf);
                    continue;
                }
            } catch (IOException | RuntimeException e) {
                closeQuietly(channel, raf);
                throw new IllegalStateException("获取雪花文件锁失败: " + lockPath, e);
            }
            Path statePath = leaseDir.resolve(String.format("worker-%04d.state", workerId));
            long lastTs = readState(statePath);
            return new FileWorkerIdLease(
                    workerId, statePath, raf, channel, lock, lastTs, syncIntervalMs);
        }
        throw new IllegalStateException(
                "没有可用 worker_id：" + leaseDir + " 下 0.." + max
                        + " 全部被占用，请扩缩容或改用 Redis 租约");
    }

    private static void closeQuietly(FileChannel channel, RandomAccessFile raf) {
        if (channel != null) {
            try {
                channel.close();
            } catch (IOException ignored) {
                // best effort
            }
        }
        if (raf != null) {
            try {
                raf.close();
            } catch (IOException ignored) {
                // best effort
            }
        }
    }

    @Override
    public void close() {
        super.close();
        try {
            if (fileLock != null && fileLock.isValid()) {
                fileLock.release();
            }
        } catch (IOException ignored) {
            // best effort
        }
        closeQuietly(channel, lockFile);
    }
}

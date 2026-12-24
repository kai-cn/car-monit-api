/*
 * @description worker_id 租约单测（Java 侧）：显式静态配置与状态持久化、文件锁分配/回收/跨实例互斥、
 *              生产模式禁止文件租约、Redis 缺失模板报错。
 * @author Tencent Hunyuan Hy
 * @date 2026-12-24 11:24:31
 * @usage mvn -pl pro-base-common test -Dtest=WorkerIdLeaseTest（需 JDK 21）
 * @dependencies JUnit 5 / AssertJ。
 */
package com.ruoyi.common.id;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Path;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class WorkerIdLeaseTest {

    private static final long T0 = 1_800_000_000_000L;

    @Test
    void staticLeasePersistsLastTimestamp(@TempDir Path tmp) {
        WorkerIdLease lease = WorkerIdLeaseFactory.acquire(
                "42", "file", tmp, 30_000L, false, null, 0, 0L);
        assertThat(lease.workerId()).isEqualTo(42);
        assertThat(lease.backend()).isEqualTo("static");
        lease.saveLastTimestamp(T0);
        lease.close();

        WorkerIdLease again = WorkerIdLeaseFactory.acquire(
                "42", "file", tmp, 30_000L, false, null, 0, 0L);
        try {
            assertThat(again.lastTimestampMs()).isEqualTo(T0);
        } finally {
            again.close();
        }
    }

    @Test
    void invalidWorkerIdRejected(@TempDir Path tmp) {
        assertThatThrownBy(() -> WorkerIdLeaseFactory.acquire(
                "abc", "file", tmp, 30_000L, false, null, 0, 0L))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> WorkerIdLeaseFactory.acquire(
                "1024", "file", tmp, 30_000L, false, null, 0, 0L))
                .isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void fileLeaseAllocatesDistinctWorkerIdsAndRecycles(@TempDir Path tmp) {
        WorkerIdLease first = FileWorkerIdLease.acquire(tmp, 0, 0L);
        WorkerIdLease second = FileWorkerIdLease.acquire(tmp, 0, 0L);
        assertThat(first.workerId()).isEqualTo(0);
        assertThat(second.workerId()).isEqualTo(1);
        first.close();
        WorkerIdLease third = FileWorkerIdLease.acquire(tmp, 0, 0L);
        try {
            assertThat(third.workerId()).isEqualTo(0);
        } finally {
            second.close();
            third.close();
        }
    }

    @Test
    void productionRejectsFileLeaseButAllowsExplicit(@TempDir Path tmp) {
        assertThatThrownBy(() -> WorkerIdLeaseFactory.acquire(
                "", "file", tmp, 30_000L, true, null, 0, 0L))
                .isInstanceOf(IllegalStateException.class)
                .hasMessageContaining("生产环境禁止本机文件租约");

        WorkerIdLease lease = WorkerIdLeaseFactory.acquire(
                "9", "file", tmp, 30_000L, true, null, 0, 0L);
        try {
            assertThat(lease.workerId()).isEqualTo(9);
            assertThat(lease.backend()).isEqualTo("static");
        } finally {
            lease.close();
        }
    }

    @Test
    void unsupportedBackendAndMissingRedisTemplateRejected(@TempDir Path tmp) {
        assertThatThrownBy(() -> WorkerIdLeaseFactory.acquire(
                "", "zookeeper", tmp, 30_000L, false, null, 0, 0L))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> WorkerIdLeaseFactory.acquire(
                "", "redis", tmp, 30_000L, false, null, 0, 0L))
                .isInstanceOf(IllegalStateException.class)
                .hasMessageContaining("StringRedisTemplate");
    }
}

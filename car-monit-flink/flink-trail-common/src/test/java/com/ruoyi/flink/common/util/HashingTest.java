/*
 * @description Hashing 输出等价性与并发正确性测试。
 *              2026-12-07 把 MessageDigest.getInstance 从「每次调用」改为 ThreadLocal 复用，
 *              属于热路径优化，必须证明输出与 JDK 原实现逐字节一致，否则会造成
 *              存量轨迹 cid 漂移、ON CONFLICT 幂等失效（同一行程写出重复行）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.util;

import org.junit.jupiter.api.Test;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;

import static org.assertj.core.api.Assertions.assertThat;

class HashingTest {

    private static final String[] SAMPLES = {
            "",
            "a",
            "赣B21E85",
            "赣B21E85|2026-12-01 00:00:00",
            "赣Y90001|2f7d1a3c-1b2e-3f40-8a9b-0c1d2e3f4a5b",
            "0360001234|0360005678|1791232701",
            "赣A12345_0",
            "重复调用同一入参必须得到同一结果",
    };

    /** 与旧实现（JDK UUID.nameUUIDFromBytes）逐字节比对，保证 cid 不漂移。 */
    @Test
    void stableUuidShouldMatchJdkNameUuidFromBytes() {
        for (String sample : SAMPLES) {
            String expected = UUID.nameUUIDFromBytes(sample.getBytes(StandardCharsets.UTF_8)).toString();
            assertThat(Hashing.stableUuid(sample))
                    .as("stableUuid(%s)", sample)
                    .isEqualTo(expected);
        }
    }

    /** 与旧实现（每次 getInstance + Character.forDigit）逐字节比对。 */
    @Test
    void md5HexShouldMatchReferenceImplementation() throws Exception {
        for (String sample : SAMPLES) {
            byte[] bytes = MessageDigest.getInstance("MD5").digest(sample.getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder(bytes.length * 2);
            for (byte b : bytes) {
                sb.append(Character.forDigit((b >> 4) & 0xF, 16));
                sb.append(Character.forDigit(b & 0xF, 16));
            }
            assertThat(Hashing.md5Hex(sample)).as("md5Hex(%s)", sample).isEqualTo(sb.toString());
        }
    }

    /** ThreadLocal 复用后仍必须线程安全：并发调用结果与单线程一致。 */
    @Test
    void shouldBeThreadSafeUnderConcurrentUse() throws Exception {
        List<String> expected = new ArrayList<String>();
        for (String sample : SAMPLES) {
            expected.add(Hashing.md5Hex(sample) + "|" + Hashing.stableUuid(sample));
        }

        ExecutorService pool = Executors.newFixedThreadPool(8);
        try {
            List<Future<String>> futures = new ArrayList<Future<String>>();
            for (int round = 0; round < 200; round++) {
                for (final String sample : SAMPLES) {
                    futures.add(pool.submit(new Callable<String>() {
                        @Override
                        public String call() {
                            return Hashing.md5Hex(sample) + "|" + Hashing.stableUuid(sample);
                        }
                    }));
                }
            }
            int i = 0;
            for (Future<String> future : futures) {
                assertThat(future.get()).as("并发结果 #%d", i).isEqualTo(expected.get(i % SAMPLES.length));
                i++;
            }
        } finally {
            pool.shutdownNow();
        }
    }

    /** trailCid 必须只由车牌与首点决定，与调用顺序/线程无关。 */
    @Test
    void trailCidShouldBeStable() {
        String first = Hashing.trailCid("赣B21E85", "point-1");
        String second = Hashing.trailCid("赣B21E85", "point-1");
        assertThat(first).isEqualTo(second).hasSize(32);
        assertThat(Hashing.trailCid("赣B21E85", "point-2")).isNotEqualTo(first);
        assertThat(Hashing.trailCid("赣B21E86", "point-1")).isNotEqualTo(first);
    }
}

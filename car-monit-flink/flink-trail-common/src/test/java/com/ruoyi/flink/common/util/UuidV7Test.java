/*
 * @description UUIDv7 生成器回归：版本/变体、时间有序、毫秒单调、确定性 fromSeed。
 */
package com.ruoyi.flink.common.util;

import org.junit.jupiter.api.Test;

import java.util.HashSet;
import java.util.Set;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class UuidV7Test {

    @Test
    void nextProducesMonotonicTimeOrderedV7() {
        long base = 1_760_000_000_000L;
        Set<UUID> seen = new HashSet<UUID>();
        UUID prev = null;
        for (int i = 0; i < 20000; i++) {
            UUID u = UuidV7.next(base + i / 3);
            assertTrue(UuidV7.isV7(u), "must be v7: " + u);
            assertEquals(7, u.version());
            assertEquals(2, u.variant());
            assertTrue(seen.add(u), "duplicate uuid: " + u);
            assertTrue(UuidV7.timestampMillis(u) >= base, "embedded timestamp: " + u);
            if (prev != null) {
                assertTrue(u.compareTo(prev) >= 0, "must be monotonic: " + prev + " -> " + u);
            }
            prev = u;
        }
    }

    @Test
    void fromSeedIsDeterministicAndStillV7() {
        long ms = 1_760_000_000_000L;
        UUID a = UuidV7.fromSeed(ms, "cid|op|payload");
        UUID b = UuidV7.fromSeed(ms, "cid|op|payload");
        UUID c = UuidV7.fromSeed(ms, "cid|op|other");
        assertEquals(a, b);
        assertFalse(a.equals(c));
        assertTrue(UuidV7.isV7(a));
        assertEquals(ms, UuidV7.timestampMillis(a));
    }

    @Test
    void helperRejectsV4() {
        UUID v4 = UUID.randomUUID();
        assertFalse(UuidV7.isV7(v4));
        assertFalse(UuidV7.isV7((String) null));
        assertFalse(UuidV7.isV7("not-a-uuid"));
    }
}

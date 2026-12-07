/*
 * @description BUG-06 第二层（毒丸熔断）行为测试。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.job.sink;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

class RejectionCircuitBreakerTest {

    @Test
    void doesNotTripBelowMinEvents() {
        RejectionCircuitBreaker breaker = new RejectionCircuitBreaker(100, 50, 0.5);
        for (int i = 0; i < 40; i++) {
            breaker.recordReject();
        }
        assertEquals(40, breaker.sampled());
        assertFalse(breaker.tripped());
    }

    @Test
    void doesNotTripBelowRatio() {
        RejectionCircuitBreaker breaker = new RejectionCircuitBreaker(100, 50, 0.5);
        for (int i = 0; i < 50; i++) {
            breaker.recordOk();
        }
        assertFalse(breaker.tripped());
    }

    @Test
    void tripsAtMinEventsWithHighRatio() {
        RejectionCircuitBreaker breaker = new RejectionCircuitBreaker(100, 50, 0.5);
        for (int i = 0; i < 49; i++) {
            breaker.recordReject();
        }
        breaker.recordOk();
        assertEquals(50, breaker.sampled());
        assertTrue(breaker.tripped());
    }

    @Test
    void windowIsSliding() {
        // 窗口 10、最少 8 条、阈值 50%：先全拒熔断，再灌入足够 OK 把窗口「洗白」
        RejectionCircuitBreaker breaker = new RejectionCircuitBreaker(10, 8, 0.5);
        for (int i = 0; i < 10; i++) {
            breaker.recordReject();
        }
        assertTrue(breaker.tripped());
        for (int i = 0; i < 10; i++) {
            breaker.recordOk();
        }
        assertEquals(0, breaker.rejectCount());
        assertFalse(breaker.tripped());
    }

    @Test
    void ratioBoundaryIsInclusive() {
        RejectionCircuitBreaker breaker = new RejectionCircuitBreaker(100, 100, 0.5);
        for (int i = 0; i < 50; i++) {
            breaker.recordOk();
        }
        for (int i = 0; i < 50; i++) {
            breaker.recordReject();
        }
        assertTrue(breaker.tripped());
    }

    @Test
    void rejectsIllegalParameters() {
        assertThrows(IllegalArgumentException.class, () -> new RejectionCircuitBreaker(0, 10, 0.5));
        assertThrows(IllegalArgumentException.class, () -> new RejectionCircuitBreaker(100, 10, 1.5));
        assertThrows(IllegalArgumentException.class, () -> new RejectionCircuitBreaker(100, 0, 0.5));
    }
}

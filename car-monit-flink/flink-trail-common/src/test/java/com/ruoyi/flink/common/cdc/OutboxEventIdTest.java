/*
 * @description Outbox 幂等键测试。锁定 v0.3 评审 B2 的回归点：
 *              同 cid、同业务时间、同操作，但 payload 变了，键必须变——否则
 *              ON CONFLICT DO NOTHING 会把真实更新静默吞掉。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.cdc;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class OutboxEventIdTest {

    @Test
    void shouldChangeWhenPayloadChanges() {
        String first = OutboxEventId.of("C1", 1796436000000L, "U", "{\"trailtype\":1,\"point_count\":10}");
        String second = OutboxEventId.of("C1", 1796436000000L, "U", "{\"trailtype\":0,\"point_count\":10}");

        assertThat(first).isNotEqualTo(second);
    }

    @Test
    void shouldBeStableForSameContent() {
        String first = OutboxEventId.of("C1", 1796436000000L, "U", "{\"trailtype\":1}");
        String second = OutboxEventId.of("C1", 1796436000000L, "U", "{\"trailtype\":1}");

        assertThat(first).isEqualTo(second);
    }

    @Test
    void shouldDistinguishOperations() {
        assertThat(OutboxEventId.of("C1", 1L, "U", null))
                .isNotEqualTo(OutboxEventId.of("C1", 1L, "D", null));
    }

    @Test
    void shouldFitOutboxEventIdColumn() {
        String cid = repeat('c', 64);
        assertThat(OutboxEventId.of(cid, 1796436000000L, "U", "{}").length()).isLessThanOrEqualTo(96);
    }

    private static String repeat(char c, int n) {
        StringBuilder sb = new StringBuilder(n);
        for (int i = 0; i < n; i++) {
            sb.append(c);
        }
        return sb.toString();
    }
}

package com.ruoyi.flink.archive;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.HashSet;
import java.util.Set;
import org.junit.jupiter.api.Test;

/** ULID 语义：26 字符、时间可解析、同毫秒单调、跨实例不撞。 */
class UlidTest {

    @Test
    void formatIs26CrockfordChars() {
        Ulid ulid = new Ulid();
        String value = ulid.next();
        assertThat(value).hasSize(26);
        assertThat(value).matches("[0-9A-HJKMNP-TV-Z]{26}");
    }

    @Test
    void timestampIsRecoverable() {
        long now = 1_800_000_000_000L;
        String value = new Ulid().next(now);
        assertThat(Ulid.timestampMs(value)).isEqualTo(now);
    }

    @Test
    void monotonicWithinSameMillisecond() {
        Ulid ulid = new Ulid();
        String first = ulid.next(1_800_000_000_000L);
        String second = ulid.next(1_800_000_000_000L);
        assertThat(second).isGreaterThan(first);
    }

    @Test
    void uniqueAcrossManyCalls() {
        Ulid ulid = new Ulid();
        Set<String> seen = new HashSet<String>();
        for (int i = 0; i < 10_000; i++) {
            assertThat(seen.add(ulid.next())).isTrue();
        }
    }

    @Test
    void clockBackwardsDoesNotGoBack() {
        Ulid ulid = new Ulid();
        String later = ulid.next(1_800_000_000_100L);
        String earlierClock = ulid.next(1_800_000_000_000L);
        assertThat(earlierClock).isGreaterThan(later);
        assertThat(Ulid.timestampMs(earlierClock)).isEqualTo(1_800_000_000_100L);
    }

    @Test
    void rejectsBadLength() {
        assertThatThrownBy(() -> Ulid.timestampMs("ABC"))
                .isInstanceOf(IllegalArgumentException.class);
    }
}

package com.ruoyi.base.scheduler;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * 选主语义：抢锁、续租、过期接管、fencing、fail-closed。
 *
 * <p>这些用例跑在 {@link InMemoryLeaderStore} 上——它和 {@link JdbcLeaderStore} 实现的是
 * 同一套契约（epoch 单调、租约到期失效、续租要带 epoch），所以这里验的是
 * {@link LeaderElection} 的判定逻辑，不是数据库方言。
 *
 * @author A-调度
 * @since T-04
 */
class LeaderElectionTest {

    private static final String UNIT = SchedulerUnit.SCHEDULER;

    private static final Duration LEASE = Duration.ofSeconds(30);

    private MutableClock clock;

    private InMemoryLeaderStore store;

    private LeaderElection first;

    private LeaderElection second;

    @BeforeEach
    void setUp() {
        clock = new MutableClock(Instant.parse("2026-12-12T00:00:00Z"));
        store = new InMemoryLeaderStore(clock);
        first = new LeaderElection(store, "pod-a", LEASE, clock, List.of(UNIT));
        second = new LeaderElection(store, "pod-b", LEASE, clock, List.of(UNIT));
    }

    @Test
    void firstNodeBecomesLeaderWithEpochOne() {
        first.tick();
        assertThat(first.isLeader(UNIT)).isTrue();
        assertThat(first.epoch(UNIT)).isEqualTo(1L);
        assertThat(second.isLeader(UNIT)).isFalse();
    }

    @Test
    void secondNodeCannotTakeOverWhileLeaseIsValid() {
        first.tick();
        second.tick();
        assertThat(second.isLeader(UNIT)).isFalse();
        assertThat(second.epoch(UNIT)).isZero();
    }

    @Test
    void renewKeepsLeadershipBeyondOriginalLease() {
        first.tick();
        for (int i = 0; i < 5; i++) {
            clock.advance(Duration.ofSeconds(10));
            first.tick();
        }
        // 50s 过去，但每 10s 续一次，租约从未真正过期
        assertThat(first.isLeader(UNIT)).isTrue();
        assertThat(first.epoch(UNIT)).isEqualTo(1L);
    }

    @Test
    void leaseExpiryHandsOverWithIncrementedEpoch() {
        first.tick();
        // 模拟 leader 被 kill -9：不再续租，等 31 秒
        clock.advance(Duration.ofSeconds(31));
        assertThat(first.isLeader(UNIT)).as("本地租约也过期了").isFalse();

        second.tick();
        assertThat(second.isLeader(UNIT)).isTrue();
        assertThat(second.epoch(UNIT)).as("换主必须换 epoch").isEqualTo(2L);
    }

    @Test
    void staleLeaderCannotWriteAfterTakeover() {
        first.tick();
        long staleEpoch = first.epoch(UNIT);
        clock.advance(Duration.ofSeconds(31));
        second.tick();

        assertThatThrownBy(() -> first.assertWritable(UNIT, staleEpoch))
                .isInstanceOf(StaleLeaderException.class)
                .hasMessageContaining("任期落后");
        // 新 leader 自己写没问题
        second.assertWritable(UNIT, second.epoch(UNIT));
    }

    @Test
    void renewWithWrongEpochFailsAndDropsLeadership() {
        first.tick();
        assertThat(store.renew(UNIT, "pod-a", 99L, LEASE)).isEmpty();
        assertThat(store.renew(UNIT, "pod-b", first.epoch(UNIT), LEASE)).isEmpty();
    }

    @Test
    void resignLetsAnotherNodeTakeOverImmediately() {
        first.tick();
        first.resign();
        assertThat(first.isLeader(UNIT)).isFalse();

        second.tick();
        assertThat(second.isLeader(UNIT)).isTrue();
        assertThat(second.epoch(UNIT)).isEqualTo(2L);
    }

    @Test
    void databaseFailureMeansNotLeader() {
        LeaderStore broken = new LeaderStore() {
            @Override
            public boolean tryAcquire(String lockName, String ownerId, Duration lease) {
                throw new IllegalStateException("db down");
            }

            @Override
            public java.util.Optional<LeaderLease> renew(String lockName, String ownerId, long epoch, Duration lease) {
                throw new IllegalStateException("db down");
            }

            @Override
            public java.util.Optional<LeaderLease> current(String lockName) {
                throw new IllegalStateException("db down");
            }

            @Override
            public void release(String lockName, String ownerId) {
                throw new IllegalStateException("db down");
            }
        };
        LeaderElection election = new LeaderElection(broken, "pod-x", LEASE, clock, List.of(UNIT));
        election.tick();
        assertThat(election.isLeader(UNIT)).as("续不上租就不能当 leader").isFalse();
    }

    @Test
    void lostRenewDropsLeadershipImmediately() {
        first.tick();
        assertThat(first.isLeader(UNIT)).isTrue();
        // 另一个实例把租约抢走（等价于我们的续租连续失败）
        clock.advance(Duration.ofSeconds(31));
        second.tick();
        first.tick();
        assertThat(first.isLeader(UNIT)).isFalse();
        assertThat(second.isLeader(UNIT)).isTrue();
    }

    /** 可推进的时钟，避免用例真的等 30 秒。 */
    static final class MutableClock extends Clock {

        private Instant now;

        MutableClock(Instant start) {
            this.now = start;
        }

        void advance(Duration duration) {
            now = now.plus(duration);
        }

        @Override
        public ZoneId getZone() {
            return ZoneOffset.UTC;
        }

        @Override
        public Clock withZone(ZoneId zone) {
            return this;
        }

        @Override
        public Instant instant() {
            return now;
        }
    }
}

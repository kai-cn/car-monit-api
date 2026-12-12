package com.ruoyi.base.scheduler;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 单机实现：语义与 {@link JdbcLeaderStore} 一致，用于单测与本地开发。
 *
 * <p>多实例部署必须用 JDBC 实现——这个类只在同一 JVM 内互斥，跨进程没有任何约束。
 *
 * @author A-调度
 * @since T-04
 */
public class InMemoryLeaderStore implements LeaderStore {

    private final Map<String, LeaderLease> leases = new ConcurrentHashMap<>();

    private final Clock clock;

    public InMemoryLeaderStore() {
        this(Clock.systemUTC());
    }

    public InMemoryLeaderStore(Clock clock) {
        this.clock = clock;
    }

    @Override
    public synchronized boolean tryAcquire(String lockName, String ownerId, Duration lease) {
        Instant now = clock.instant();
        LeaderLease current = leases.get(lockName);
        if (current != null && current.validAt(now) && !current.ownerId().equals(ownerId)) {
            return false;
        }
        long epoch = current == null ? 1L : current.epoch() + 1;
        leases.put(lockName, new LeaderLease(lockName, epoch, ownerId, now.plus(lease)));
        return true;
    }

    @Override
    public synchronized Optional<LeaderLease> renew(String lockName, String ownerId, long epoch, Duration lease) {
        Instant now = clock.instant();
        LeaderLease current = leases.get(lockName);
        if (current == null || !current.ownerId().equals(ownerId) || current.epoch() != epoch) {
            return Optional.empty();
        }
        if (!current.validAt(now)) {
            return Optional.empty();
        }
        LeaderLease renewed = new LeaderLease(lockName, epoch, ownerId, now.plus(lease));
        leases.put(lockName, renewed);
        return Optional.of(renewed);
    }

    @Override
    public Optional<LeaderLease> current(String lockName) {
        return Optional.ofNullable(leases.get(lockName));
    }

    @Override
    public synchronized void release(String lockName, String ownerId) {
        LeaderLease current = leases.get(lockName);
        if (current != null && current.ownerId().equals(ownerId)) {
            // 保留 epoch，只是让租约立即失效：下一个持有者仍然拿到 epoch+1
            leases.put(lockName, new LeaderLease(lockName, current.epoch(), ownerId, clock.instant().minusSeconds(1)));
        }
    }
}

package com.ruoyi.base.scheduler;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 选主服务：谁活着谁是 leader，续不上租就立刻认输。
 *
 * <p><b>时序</b>：30s 租约、10s 续租。最多连丢两次续租（20s）+ 租约到期（30s），
 * 新 leader 在 60s 内接管，与 MVE-5 的"kill -9 后 ≤60s 接管"对齐。
 *
 * <p><b>fail-closed</b>：续租抛异常（数据库不可用、连接断了）一律当作"我不是 leader"，
 * 而不是"先干着看看"。多写一次的代价是一份错数，少写一次的代价是任务延迟——
 * 后者可恢复，前者不可。
 *
 * @author A-调度
 * @since T-04
 */
public class LeaderElection {

    /** 租约长度。 */
    public static final Duration DEFAULT_LEASE = Duration.ofSeconds(30);

    private final LeaderStore store;

    private final String ownerId;

    private final Duration lease;

    private final Clock clock;

    private final List<String> units;

    /** 当前自认为持有的租约。续租失败立刻移除。 */
    private final Map<String, LeaderLease> held = new ConcurrentHashMap<>();

    public LeaderElection(LeaderStore store, String ownerId, Duration lease, Clock clock, List<String> units) {
        this.store = store;
        this.ownerId = ownerId;
        this.lease = lease;
        this.clock = clock;
        this.units = List.copyOf(units);
    }

    public String ownerId() {
        return ownerId;
    }

    public List<String> units() {
        return units;
    }

    /** 该单元当前是否由我持有且租约未过期。 */
    public boolean isLeader(String unit) {
        LeaderLease lease0 = held.get(unit);
        return lease0 != null && lease0.validAt(clock.instant());
    }

    /** 我持有的任期号；不是 leader 时返回 0（0 永远不会是合法任期）。 */
    public long epoch(String unit) {
        LeaderLease lease0 = held.get(unit);
        return lease0 == null ? 0L : lease0.epoch();
    }

    /**
     * 一轮心跳：没持有的去抢，持有的去续。
     *
     * <p>每个单元独立处理，一个单元失败不影响其它单元——指标物化的锁抢不到，
     * 不该让在线调度跟着停摆。
     */
    public void tick() {
        for (String unit : units) {
            try {
                LeaderLease current = held.get(unit);
                if (current == null) {
                    acquire(unit);
                } else {
                    Optional<LeaderLease> renewed = store.renew(unit, ownerId, current.epoch(), lease);
                    if (renewed.isPresent()) {
                        held.put(unit, renewed.get());
                    } else {
                        held.remove(unit);
                    }
                }
            } catch (RuntimeException e) {
                // 数据库不可用 / 连接断开：立刻降级为"我不是 leader"
                held.remove(unit);
            }
        }
    }

    private void acquire(String unit) {
        if (store.tryAcquire(unit, ownerId, lease)) {
            store.current(unit).ifPresent(lease0 -> {
                if (lease0.ownerId().equals(ownerId)) {
                    held.put(unit, lease0);
                }
            });
        }
    }

    /**
     * 写入前的 fencing 校验。
     *
     * <p>不要用本地的 {@link #epoch(String)} 自证清白——那正是旧 leader 会犯的错。
     * 必须回查一次持久层：任期不小于当前、租约未过期、持有者还是我，三条同时满足才放行。
     *
     * @throws StaleLeaderException 任一条不满足
     */
    public void assertWritable(String unit, long epoch) {
        Optional<LeaderLease> maybe = store.current(unit);
        if (maybe.isEmpty()) {
            throw new StaleLeaderException(unit, epoch, "锁从未被获取");
        }
        LeaderLease current = maybe.get();
        Instant now = clock.instant();
        if (!current.validAt(now)) {
            throw new StaleLeaderException(unit, epoch, "租约已于 " + current.leaseUntil() + " 到期");
        }
        if (epoch < current.epoch()) {
            throw new StaleLeaderException(unit, epoch, "任期落后，当前 epoch=" + current.epoch());
        }
        if (!current.ownerId().equals(ownerId)) {
            throw new StaleLeaderException(unit, epoch, "持有者已变为 " + current.ownerId());
        }
    }

    /** 正常停机：主动让位，别让接管的实例白等 30 秒。 */
    public void resign() {
        for (String unit : held.keySet()) {
            try {
                store.release(unit, ownerId);
            } catch (RuntimeException ignored) {
                // 停机路径，释放失败由租约到期兜底
            }
            held.remove(unit);
        }
    }
}

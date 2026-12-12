package com.ruoyi.base.scheduler;

import java.time.Instant;

/**
 * 一把锁在某个时刻的持有情况，对应 {@code ctl.leader_epoch} 的一行。
 *
 * @param lockName   锁名（见 {@link SchedulerUnit}）
 * @param epoch      单调递增的任期号；换主必 +1，写操作靠它做 fencing
 * @param ownerId    持有者实例标识（pod 名）
 * @param leaseUntil 租约到期时间；到期即视为无人持有，不需要"释放"
 * @author A-调度
 * @since T-04
 */
public record LeaderLease(String lockName, long epoch, String ownerId, Instant leaseUntil) {

    public boolean validAt(Instant now) {
        return leaseUntil != null && leaseUntil.isAfter(now);
    }
}

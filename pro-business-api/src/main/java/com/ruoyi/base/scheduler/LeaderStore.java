package com.ruoyi.base.scheduler;

import java.time.Duration;
import java.util.Optional;

/**
 * 选主的持久化边界。生产实现是 {@link JdbcLeaderStore}（Postgres advisory lock），
 * 测试与本地单机用 {@link InMemoryLeaderStore}。
 *
 * <p>接口刻意只暴露四个动作，不含"心跳"之类的抽象：选主的全部语义就是
 * <b>抢锁 → 拿任期 → 续租 → 到期失效</b>，多一层抽象只会让 fencing 更难验证。
 *
 * @author A-调度
 * @since T-04
 */
public interface LeaderStore {

    /**
     * 尝试成为 leader。
     *
     * <p>成功时任期 +1：旧 leader 即使还活着，它的 epoch 也已经落后，
     * 后续写入会被 {@link LeaderElection#assertWritable} 挡掉。
     *
     * @return true 表示抢到（或本来就是我且租约未到期）
     */
    boolean tryAcquire(String lockName, String ownerId, Duration lease);

    /**
     * 续租；owner 与 epoch 都对得上才算成功（防止旧 leader 复活后续租）。
     *
     * <p>返回续租后的租约而不是 boolean：到期时间必须由持久层给，本地算会和数据库时钟
     * 差几秒——那几秒正好是旧 leader 以为自己还活着、继续写的窗口。
     */
    Optional<LeaderLease> renew(String lockName, String ownerId, long epoch, Duration lease);

    /** 当前持有情况；从未被抢过则返回空。 */
    Optional<LeaderLease> current(String lockName);

    /** 主动释放（正常停机用）；不释放也会在租约到期后失效。 */
    void release(String lockName, String ownerId);
}

package com.ruoyi.base.scheduler;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.Duration;
import java.time.Instant;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;
import javax.sql.DataSource;

/**
 * Postgres 选主：{@code pg_try_advisory_lock} 保证同一时刻只有一个持有者，
 * {@code ctl.leader_epoch} 提供 fencing 用的任期号。
 *
 * <p><b>为什么自己管连接</b>：{@code pg_try_advisory_lock} 是<b>会话级</b>锁，
 * 锁跟着连接走。用 JdbcTemplate 每次拿新连接，加锁和解锁会落在不同会话上，
 * 锁要么永远不释放、要么释放了个寂寞。所以这里为每把锁持有一条专用连接：
 * 抢到锁就留着，进程崩溃时连接断开、锁自动释放——这正好是我们想要的失效语义。
 *
 * <p>任期号只在"换人"时 +1。旧 leader 因 GC 暂停醒来后仍然拿着旧 epoch，
 * 写入端用 {@link LeaderElection#assertWritable} 一比就知道自己过期了。
 *
 * @author A-调度
 * @since T-04
 */
public class JdbcLeaderStore implements LeaderStore, AutoCloseable {

    /** 抢锁 + 任期 +1；租约未到期且持有者是别人时返回 0 行。 */
    private static final String ACQUIRE_SQL =
            "INSERT INTO ctl.leader_epoch (lock_name, epoch, owner_id, lease_until, updated_at) "
            + "VALUES (?, 1, ?, now() + make_interval(secs => ?), now()) "
            + "ON CONFLICT (lock_name) DO UPDATE "
            + "   SET epoch = ctl.leader_epoch.epoch + 1, "
            + "       owner_id = EXCLUDED.owner_id, "
            + "       lease_until = EXCLUDED.lease_until, "
            + "       updated_at = now() "
            + " WHERE ctl.leader_epoch.lease_until <= now() "
            + "    OR ctl.leader_epoch.owner_id = EXCLUDED.owner_id";

    private static final String RENEW_SQL =
            "UPDATE ctl.leader_epoch SET lease_until = now() + make_interval(secs => ?), updated_at = now() "
            + " WHERE lock_name = ? AND owner_id = ? AND epoch = ? "
            + " RETURNING epoch, owner_id, lease_until";

    private static final String CURRENT_SQL =
            "SELECT epoch, owner_id, lease_until FROM ctl.leader_epoch WHERE lock_name = ?";

    private final DataSource dataSource;

    /** 锁名 -> 专用连接（持锁会话）。 */
    private final Map<String, Connection> sessions = new ConcurrentHashMap<>();

    public JdbcLeaderStore(DataSource dataSource) {
        this.dataSource = dataSource;
    }

    @Override
    public synchronized boolean tryAcquire(String lockName, String ownerId, Duration lease) {
        Connection connection = sessions.get(lockName);
        if (connection == null) {
            connection = openAndLock(lockName);
            if (connection == null) {
                return false;
            }
            sessions.put(lockName, connection);
        }
        try (PreparedStatement ps = connection.prepareStatement(ACQUIRE_SQL)) {
            ps.setString(1, lockName);
            ps.setString(2, ownerId);
            ps.setLong(3, Math.max(1, lease.getSeconds()));
            int rows = ps.executeUpdate();
            if (rows == 0) {
                // 锁在我手里，但上一任的租约还没到期：保留会话等它过期，别把锁让出去
                return false;
            }
            return true;
        } catch (SQLException e) {
            releaseSession(lockName);
            throw new IllegalStateException("选主失败: " + lockName, e);
        }
    }

    @Override
    public Optional<LeaderLease> renew(String lockName, String ownerId, long epoch, Duration lease) {
        Connection connection = sessions.get(lockName);
        if (connection == null) {
            return Optional.empty();
        }
        try (PreparedStatement ps = connection.prepareStatement(RENEW_SQL)) {
            ps.setLong(1, Math.max(1, lease.getSeconds()));
            ps.setString(2, lockName);
            ps.setString(3, ownerId);
            ps.setLong(4, epoch);
            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    releaseSession(lockName);
                    return Optional.empty();
                }
                return Optional.of(new LeaderLease(lockName, rs.getLong("epoch"),
                        rs.getString("owner_id"), rs.getTimestamp("lease_until").toInstant()));
            }
        } catch (SQLException e) {
            releaseSession(lockName);
            throw new IllegalStateException("续租失败: " + lockName, e);
        }
    }

    @Override
    public Optional<LeaderLease> current(String lockName) {
        try (Connection connection = dataSource.getConnection();
             PreparedStatement ps = connection.prepareStatement(CURRENT_SQL)) {
            ps.setString(1, lockName);
            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    return Optional.empty();
                }
                Instant until = rs.getTimestamp("lease_until").toInstant();
                return Optional.of(new LeaderLease(lockName, rs.getLong("epoch"),
                        rs.getString("owner_id"), until));
            }
        } catch (SQLException e) {
            throw new IllegalStateException("读取选主状态失败: " + lockName, e);
        }
    }

    @Override
    public synchronized void release(String lockName, String ownerId) {
        Connection connection = sessions.get(lockName);
        if (connection == null) {
            return;
        }
        try (PreparedStatement ps = connection.prepareStatement(
                "UPDATE ctl.leader_epoch SET lease_until = now() WHERE lock_name = ? AND owner_id = ?")) {
            ps.setString(1, lockName);
            ps.setString(2, ownerId);
            ps.executeUpdate();
        } catch (SQLException ignored) {
            // 释放失败不影响正确性：租约到期后自然失效
        } finally {
            releaseSession(lockName);
        }
    }

    @Override
    public synchronized void close() {
        for (String lockName : sessions.keySet().toArray(new String[0])) {
            releaseSession(lockName);
        }
    }

    /** 抢会话级 advisory lock；抢不到返回 null。 */
    private Connection openAndLock(String lockName) {
        Connection connection = null;
        try {
            connection = dataSource.getConnection();
            try (PreparedStatement ps = connection.prepareStatement(
                    "SELECT pg_try_advisory_lock(hashtext(?))")) {
                ps.setString(1, lockName);
                try (ResultSet rs = ps.executeQuery()) {
                    if (rs.next() && rs.getBoolean(1)) {
                        return connection;
                    }
                }
            }
            connection.close();
            return null;
        } catch (SQLException e) {
            closeQuietly(connection);
            throw new IllegalStateException("抢锁失败: " + lockName, e);
        }
    }

    private void releaseSession(String lockName) {
        Connection connection = sessions.remove(lockName);
        if (connection == null) {
            return;
        }
        try (PreparedStatement ps = connection.prepareStatement(
                "SELECT pg_advisory_unlock(hashtext(?))")) {
            ps.setString(1, lockName);
            ps.execute();
        } catch (SQLException ignored) {
            // 连接已断时锁已自动释放
        } finally {
            closeQuietly(connection);
        }
    }

    private static void closeQuietly(Connection connection) {
        if (connection == null) {
            return;
        }
        try {
            connection.close();
        } catch (SQLException ignored) {
            // ignore
        }
    }
}

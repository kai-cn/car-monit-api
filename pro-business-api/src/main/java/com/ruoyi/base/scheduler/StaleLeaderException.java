package com.ruoyi.base.scheduler;

/**
 * 旧 leader 醒来后发现任期已过期——此时必须<b>放弃写入</b>，不能"重试到成功"。
 *
 * <p>典型场景：leader 因 GC 暂停 40 秒，租约过期，新 leader 已接管并开始物化；
 * 旧 leader 恢复后继续写同一窗口，会把新结果覆盖成旧结果。带上 epoch 校验，
 * 这种写入会被拒，代价是一次任务失败，而不是一份错数。
 *
 * @author A-调度
 * @since T-04
 */
public class StaleLeaderException extends RuntimeException {

    private static final long serialVersionUID = 1L;

    private final String lockName;

    private final long epoch;

    public StaleLeaderException(String lockName, long epoch, String reason) {
        super("不是有效 leader（" + lockName + " epoch=" + epoch + "）：" + reason);
        this.lockName = lockName;
        this.epoch = epoch;
    }

    public String lockName() {
        return lockName;
    }

    public long epoch() {
        return epoch;
    }
}

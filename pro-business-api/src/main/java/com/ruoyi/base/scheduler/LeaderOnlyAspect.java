package com.ruoyi.base.scheduler;

import java.util.concurrent.atomic.AtomicLong;
import org.aspectj.lang.ProceedingJoinPoint;
import org.aspectj.lang.annotation.Around;
import org.aspectj.lang.annotation.Aspect;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * 非 leader 直接跳过被 {@link LeaderOnly} 标注的方法。
 *
 * <p>返回 {@code null} 而不是抛异常：定时任务没有调用方等结果，抛异常只会在日志里
 * 刷一片"任务失败"，把真正的故障淹掉。跳过是正常状态，按 debug 记。
 *
 * <p>跳过的次数会累计在 {@link #skipped()}，便于运维确认"这个实例确实在待命"，
 * 而不是悄悄挂了。
 *
 * @author A-调度
 * @since T-04
 */
@Aspect
public class LeaderOnlyAspect {

    private static final Logger log = LoggerFactory.getLogger(LeaderOnlyAspect.class);

    private final LeaderElection election;

    private final AtomicLong skipped = new AtomicLong();

    public LeaderOnlyAspect(LeaderElection election) {
        this.election = election;
    }

    @Around("@annotation(leaderOnly)")
    public Object around(ProceedingJoinPoint joinPoint, LeaderOnly leaderOnly) throws Throwable {
        String unit = leaderOnly.value();
        if (!election.isLeader(unit)) {
            skipped.incrementAndGet();
            if (log.isDebugEnabled()) {
                log.debug("[选主] 非 leader，跳过 {}.{}（单元 {}）",
                        joinPoint.getTarget().getClass().getSimpleName(),
                        joinPoint.getSignature().getName(), unit);
            }
            return null;
        }
        return joinPoint.proceed();
    }

    /** 累计跳过次数（测试与运维探针用）。 */
    public long skipped() {
        return skipped.get();
    }
}

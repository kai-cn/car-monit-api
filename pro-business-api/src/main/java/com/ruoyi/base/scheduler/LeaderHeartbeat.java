package com.ruoyi.base.scheduler;

import jakarta.annotation.PreDestroy;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

/**
 * 选主心跳：每 10s 抢一次 / 续一次租。
 *
 * <p>本方法<b>不</b>加 {@link LeaderOnly}——它就是选举本身，所有实例都要跑。
 * 这是全仓唯一允许"无归属"的 {@code @Scheduled}，白名单写在
 * {@code ScheduledTaskOwnershipTest} 里并注明原因。
 *
 * @author A-调度
 * @since T-04
 */
@Component
@ConditionalOnProperty(prefix = "scheduler.leader", name = "enabled", havingValue = "true", matchIfMissing = true)
public class LeaderHeartbeat {

    private static final Logger log = LoggerFactory.getLogger(LeaderHeartbeat.class);

    private final LeaderElection election;

    public LeaderHeartbeat(LeaderElection election) {
        this.election = election;
    }

    @Scheduled(initialDelayString = "${scheduler.leader.initial-delay-ms:5000}",
            fixedDelayString = "${scheduler.leader.renew-ms:10000}")
    public void beat() {
        boolean wasLeader = election.isLeader(SchedulerUnit.SCHEDULER);
        election.tick();
        boolean isLeader = election.isLeader(SchedulerUnit.SCHEDULER);
        if (wasLeader != isLeader) {
            log.warn("[选主] 调度单元角色变更: {} -> {} (owner={}, epoch={})",
                    wasLeader ? "leader" : "follower", isLeader ? "leader" : "follower",
                    election.ownerId(), election.epoch(SchedulerUnit.SCHEDULER));
        }
    }

    @PreDestroy
    public void shutdown() {
        election.resign();
        log.info("[选主] 已主动让位（owner={}）", election.ownerId());
    }
}

package com.ruoyi.base.scheduler;

import java.time.Clock;
import java.time.Duration;
import java.util.Arrays;
import java.util.List;
import javax.sql.DataSource;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnMissingBean;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

/**
 * 选主装配。
 *
 * <p><b>开关</b>：{@code scheduler.leader.enabled}（默认 true）。关掉意味着"这个进程是唯一实例，
 * 不需要互斥"——单机开发可以关，生产多副本<b>必须开</b>，否则 27 个定时任务会重新变成
 * 多实例重复物化。
 *
 * @author A-调度
 * @since T-04
 */
@Configuration
@ConditionalOnProperty(prefix = "scheduler.leader", name = "enabled", havingValue = "true", matchIfMissing = true)
public class LeaderConfig {

    private static final Logger log = LoggerFactory.getLogger(LeaderConfig.class);

    @Bean
    @ConditionalOnMissingBean
    public LeaderStore leaderStore(DataSource dataSource) {
        return new JdbcLeaderStore(dataSource);
    }

    @Bean
    @ConditionalOnMissingBean
    public LeaderElection leaderElection(
            LeaderStore leaderStore,
            @Value("${scheduler.leader.owner-id:${HOSTNAME:local}}") String ownerId,
            @Value("${scheduler.leader.lease-seconds:30}") long leaseSeconds,
            @Value("${scheduler.leader.units:}") String units) {
        List<String> lockNames = units == null || units.isBlank()
                ? SchedulerUnit.ALL
                : Arrays.stream(units.split(",")).map(String::trim).filter(s -> !s.isEmpty()).toList();
        log.info("[选主] owner={} lease={}s units={}", ownerId, leaseSeconds, lockNames);
        return new LeaderElection(leaderStore, ownerId, Duration.ofSeconds(leaseSeconds),
                Clock.systemUTC(), lockNames);
    }

    @Bean
    @ConditionalOnMissingBean
    public LeaderOnlyAspect leaderOnlyAspect(LeaderElection leaderElection) {
        return new LeaderOnlyAspect(leaderElection);
    }
}

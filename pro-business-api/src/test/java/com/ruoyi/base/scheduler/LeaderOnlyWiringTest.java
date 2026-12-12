package com.ruoyi.base.scheduler;

import static org.assertj.core.api.Assertions.assertThat;

import java.time.Clock;
import java.time.Duration;
import java.util.List;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.springframework.context.annotation.AnnotationConfigApplicationContext;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.EnableAspectJAutoProxy;

/**
 * 装配验证：{@link LeaderOnly} 必须真的被代理拦住，不能只是个装饰性注解。
 *
 * <p>{@link LeaderOnlyAspectTest} 验的是切面逻辑本身；这里验的是"Spring 到底有没有把切面
 * 织上去"。两者缺一：切面写得再对，自动代理没开，注解就是一行注释。
 *
 * @author A-调度
 * @since T-04
 */
class LeaderOnlyWiringTest {

    @Configuration
    @EnableAspectJAutoProxy(proxyTargetClass = true)
    static class WiringConfig {
    }

    static class CountingTask {

        final AtomicInteger runs = new AtomicInteger();

        @LeaderOnly(SchedulerUnit.SCHEDULER)
        public void scheduled() {
            runs.incrementAndGet();
        }
    }

    @Test
    void followerBeanIsSkippedThroughProxy() {
        InMemoryLeaderStore store = new InMemoryLeaderStore(Clock.systemUTC());
        LeaderElection follower = new LeaderElection(store, "pod-b", Duration.ofSeconds(30),
                Clock.systemUTC(), List.of(SchedulerUnit.SCHEDULER));
        CountingTask task = new CountingTask();

        try (AnnotationConfigApplicationContext context = new AnnotationConfigApplicationContext()) {
            context.register(WiringConfig.class);
            context.registerBean(LeaderElection.class, () -> follower);
            context.registerBean(LeaderOnlyAspect.class, () -> new LeaderOnlyAspect(follower));
            context.registerBean(CountingTask.class, () -> task);
            context.refresh();

            CountingTask proxy = context.getBean(CountingTask.class);
            assertThat(proxy).as("必须是代理，否则注解不生效").isNotSameAs(task);
            proxy.scheduled();
            assertThat(task.runs.get()).isZero();
        }
    }

    @Test
    void leaderBeanExecutesThroughProxy() {
        InMemoryLeaderStore store = new InMemoryLeaderStore(Clock.systemUTC());
        LeaderElection leader = new LeaderElection(store, "pod-a", Duration.ofSeconds(30),
                Clock.systemUTC(), List.of(SchedulerUnit.SCHEDULER));
        leader.tick();
        CountingTask task = new CountingTask();

        try (AnnotationConfigApplicationContext context = new AnnotationConfigApplicationContext()) {
            context.register(WiringConfig.class);
            context.registerBean(LeaderElection.class, () -> leader);
            context.registerBean(LeaderOnlyAspect.class, () -> new LeaderOnlyAspect(leader));
            context.registerBean(CountingTask.class, () -> task);
            context.refresh();

            context.getBean(CountingTask.class).scheduled();
            assertThat(task.runs.get()).isEqualTo(1);
        }
    }
}

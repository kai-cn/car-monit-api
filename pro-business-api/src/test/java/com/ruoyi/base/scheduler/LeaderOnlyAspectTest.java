package com.ruoyi.base.scheduler;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import java.lang.reflect.Method;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import org.aspectj.lang.ProceedingJoinPoint;
import org.aspectj.lang.Signature;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * 非 leader 必须"跳过"，而不是"执行后失败"。
 *
 * <p>跳过的语义很重要：多副本下 26/27 个任务在每台机器上都不该跑，这是正常状态。
 * 如果实现成抛异常，日志里会出现大量"任务失败"，真正的故障反而看不见。
 *
 * @author A-调度
 * @since T-04
 */
class LeaderOnlyAspectTest {

    private LeaderElection election;

    private LeaderOnlyAspect aspect;

    private ProceedingJoinPoint joinPoint;

    @BeforeEach
    void setUp() {
        InMemoryLeaderStore store = new InMemoryLeaderStore(Clock.systemUTC());
        election = new LeaderElection(store, "pod-a", Duration.ofSeconds(30), Clock.systemUTC(),
                List.of(SchedulerUnit.SCHEDULER));
        aspect = new LeaderOnlyAspect(election);

        joinPoint = mock(ProceedingJoinPoint.class);
        Signature signature = mock(Signature.class);
        when(signature.getName()).thenReturn("scheduled");
        when(joinPoint.getSignature()).thenReturn(signature);
        when(joinPoint.getTarget()).thenReturn(new SampleTask());
        try {
            when(joinPoint.proceed()).thenReturn("executed");
        } catch (Throwable ignored) {
            // mock 声明
        }
    }

    private static LeaderOnly annotation() throws NoSuchMethodException {
        Method method = SampleTask.class.getDeclaredMethod("scheduled");
        return method.getAnnotation(LeaderOnly.class);
    }

    @Test
    void followerSkipsWithoutThrowing() throws Throwable {
        Object result = aspect.around(joinPoint, annotation());
        assertThat(result).isNull();
        verify(joinPoint, never()).proceed();
        assertThat(aspect.skipped()).isEqualTo(1);
    }

    @Test
    void leaderExecutes() throws Throwable {
        election.tick();
        assertThat(election.isLeader(SchedulerUnit.SCHEDULER)).isTrue();

        Object result = aspect.around(joinPoint, annotation());
        assertThat(result).isEqualTo("executed");
        verify(joinPoint).proceed();
        assertThat(aspect.skipped()).isZero();
    }

    @Test
    void losingLeaseStopsExecutionImmediately() throws Throwable {
        election.tick();
        election.resign();
        assertThat(aspect.around(joinPoint, annotation())).isNull();
        verify(joinPoint, never()).proceed();
    }

    /** 只为拿一个带注解的方法，没有业务含义。 */
    static class SampleTask {

        @LeaderOnly(SchedulerUnit.SCHEDULER)
        public void scheduled() {
        }
    }

    /** 固定时钟版本，避免与系统时钟耦合（本类不需要推进时间）。 */
    static Clock fixed() {
        return Clock.fixed(Instant.parse("2026-12-12T00:00:00Z"), ZoneOffset.UTC);
    }
}

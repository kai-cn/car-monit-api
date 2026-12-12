package com.ruoyi.base.scheduler;

import java.lang.annotation.Documented;
import java.lang.annotation.ElementType;
import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;
import java.lang.annotation.Target;

/**
 * 标记"只能由 leader 执行"的定时任务。
 *
 * <p>非 leader 实例上，被标注的方法<b>直接跳过</b>（不执行、不记失败），
 * 由 {@link LeaderOnlyAspect} 拦截。这是把 27 个无锁 {@code @Scheduled}
 * 收进单写者的唯一改动点——业务逻辑一行不动。
 *
 * <p>每个 {@code @Scheduled} 方法都必须有本注解，否则 {@code ScheduledTaskOwnershipTest}
 * 会红：没有归属的定时任务等于一个没人管的重复写入点。
 *
 * @author A-调度
 * @since T-04
 */
@Documented
@Retention(RetentionPolicy.RUNTIME)
@Target(ElementType.METHOD)
public @interface LeaderOnly {

    /** 归属单元，取 {@link SchedulerUnit} 的常量。 */
    String value() default SchedulerUnit.SCHEDULER;
}

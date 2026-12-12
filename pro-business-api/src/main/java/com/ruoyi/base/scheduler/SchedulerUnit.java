package com.ruoyi.base.scheduler;

import java.util.List;

/**
 * 三个部署单元的锁名。锁名进 {@code ctl.leader_epoch.lock_name}，不要带实例信息。
 *
 * <p>为什么单元要分开：调度、指标物化、DWS 抽数的节奏与故障域不同。合成一把锁，
 * 指标物化卡住会把调度一起拖死；拆开之后各自选主、各自续租，互不影响。
 *
 * @author A-调度
 * @since T-04
 */
public final class SchedulerUnit {

    /** 在线调度：导出清理、字典刷新、对账、outbox 中继等。 */
    public static final String SCHEDULER = "car-monit:scheduler";

    /** 指标物化：Portal 指标与 StarRocks 物化（T-07 接入）。 */
    public static final String METRICS_MATERIALIZER = "metrics-materializer";

    /** DWS 抽数：从 Backend 库迁出的批处理（T-11 接入）。 */
    public static final String DWS_WORKER = "dws-worker";

    /** 全部单元。选主服务按这个清单逐把锁续租。 */
    public static final List<String> ALL = List.of(SCHEDULER, METRICS_MATERIALIZER, DWS_WORKER);

    private SchedulerUnit() {
    }
}

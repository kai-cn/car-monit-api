package com.ruoyi.base.scheduler;

/**
 * 当前节点不是该调度单元的 leader，写操作被拒绝。
 *
 * <p>与 {@link LeaderOnly} 的"静默跳过"不同：定时任务没有调用方等结果，跳过是正常状态；
 * 但管理端点是有人按了按钮在等结果，**必须明确告诉他是"这台机器不写"而不是"写成功了"**。
 * 返回 200 却不落库，比报错更难查——运维会以为回填已经完成。
 *
 * @author A-调度
 * @since T-11
 */
public class NotLeaderException extends IllegalStateException {

    private final String unit;

    public NotLeaderException(String unit, String action) {
        super(action + " 只能由 leader 执行（调度单元 " + unit
                + "），当前节点不是 leader；请到 leader 节点重试");
        this.unit = unit;
    }

    /** 涉及的调度单元。 */
    public String unit() {
        return unit;
    }
}

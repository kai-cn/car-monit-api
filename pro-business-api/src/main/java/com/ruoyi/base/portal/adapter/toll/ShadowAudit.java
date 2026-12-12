package com.ruoyi.base.portal.adapter.toll;

/**
 * 双跑审计出口。
 *
 * <p>刻意做成接口而不是直接写日志：影子期要把 7 天的比对结果喂给对账看板，
 * 只打日志就得靠 grep 重建数据；测试也需要断言"到底记了什么"。
 */
@FunctionalInterface
public interface ShadowAudit {

    void record(ShadowComparison comparison);

    /** 空实现：未开启双跑时不做任何事，也不产生日志噪音。 */
    static ShadowAudit noop() {
        return comparison -> {
        };
    }
}

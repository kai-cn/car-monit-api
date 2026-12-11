package com.ruoyi.contract;

/**
 * 契约模块标识与版本常量。
 *
 * <p>用途只有一个：让消费方在运行期自证"我加载到的是哪个契约版本"。
 *
 * <p>典型用法是归档作业与 API 启动时各打一行日志，对账时先比对这一行——
 * 两个进程加载了不同版本的契约 jar，比哈希算法写错更难查。
 *
 * <p>本类刻意不承载任何业务逻辑，T-01 的 JCS / 校验器请另建类。
 *
 * @author A-契约
 * @since T-00
 */
public final class ContractModule {

    /** 契约主版本，与 {@code contracts/unified-platform/index.json} 的 major 对齐。 */
    public static final String CONTRACT_VERSION = "1";

    /** 实现版本。T-01 落地 JCS 后改为语义化版本，并在 CHANGELOG 记录行为变更。 */
    public static final String IMPLEMENTATION_VERSION = "0.1.0-skeleton";

    private ContractModule() {
        // 常量类，禁止实例化
    }

    /**
     * 启动自证串，直接打进日志。
     *
     * @return 形如 {@code unified-contract/1 (0.1.0-skeleton)}
     */
    public static String describe() {
        return "unified-contract/" + CONTRACT_VERSION + " (" + IMPLEMENTATION_VERSION + ")";
    }
}

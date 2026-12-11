package com.ruoyi.flink.archive;

/**
 * 归档作业标识常量。
 *
 * <p>用途：作业启动时打一行自证日志，对账时先比对这一行——两个进程跑着不同版本的
 * 归档逻辑，比位点算错更难查。
 *
 * <p>本类不承载业务逻辑；T-05 的 Source/Sink/算子请另建类。
 *
 * @author A-流
 * @since T-00
 */
public final class ArchiveModule {

    /** 写入 Bronze 的 {@code archive_source} 取值，只允许这两个（ADR-006）。 */
    public static final String SOURCE_KAFKA = "KAFKA";

    /** 人工修复写入，必须留痕；不得用它做常规回填。 */
    public static final String SOURCE_REPAIR = "REPAIR";

    /** 实现版本，T-05 落地后改为语义化版本。 */
    public static final String IMPLEMENTATION_VERSION = "0.1.0-skeleton";

    private ArchiveModule() {
        // 常量类，禁止实例化
    }

    /**
     * 启动自证串。
     *
     * @return 形如 {@code flink-trail-archive (0.1.0-skeleton)}
     */
    public static String describe() {
        return "flink-trail-archive (" + IMPLEMENTATION_VERSION + ")";
    }
}

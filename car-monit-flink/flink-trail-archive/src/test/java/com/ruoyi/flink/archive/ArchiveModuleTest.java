package com.ruoyi.flink.archive;

import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.api.Test;

/**
 * 骨架冒烟测试：证明模块进了 Flink reactor 且 Java 17 编译通过。
 *
 * <p>真正的归档语义测试由 T-05 补充，且必须包含：
 * 行数规则（重复投递产生 duplicate 行）、位点绑快照、毒丸只进 DLQ、
 * 以及与 car-monit-lakehouse 的同表对拍。
 *
 * @author A-流
 * @since T-00
 */
class ArchiveModuleTest {

    @Test
    void describeContainsModuleName() {
        assertThat(ArchiveModule.describe()).contains("flink-trail-archive");
    }

    @Test
    void archiveSourceIsRestrictedToTwoValues() {
        // ADR-006：archive_source 只允许 KAFKA / REPAIR，防止有人新增回填来源
        assertThat(ArchiveModule.SOURCE_KAFKA).isEqualTo("KAFKA");
        assertThat(ArchiveModule.SOURCE_REPAIR).isEqualTo("REPAIR");
    }

    @Test
    void runsOnJava17OrNewer() {
        // 父 POM 用 maven.compiler.release=17 强制字节码级别；这里断言运行时下限，
        // 防止有人在 CI 矩阵里把 JDK 退回 8/11（Flink 2.2.1 起不再支持）。
        assertThat(Runtime.version().feature()).isGreaterThanOrEqualTo(17);
    }
}

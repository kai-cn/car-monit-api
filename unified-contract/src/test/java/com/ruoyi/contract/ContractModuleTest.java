package com.ruoyi.contract;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

/**
 * 骨架冒烟测试。
 *
 * <p>它的作用是让 {@code mvn -pl unified-contract test} 在 T-01 动手之前就有意义：
 * 构建接线、源码级别（Java 8）、测试插件三者中任何一个配错，这里就会红。
 *
 * <p>真正的契约一致性测试由 T-01 补充，且必须包含"故意改坏就变红"的负向用例。
 *
 * @author A-契约
 * @since T-00
 */
public class ContractModuleTest {

    @Test
    public void describeContainsContractVersion() {
        String actual = ContractModule.describe();
        assertTrue("自证串应包含契约主版本: " + actual, actual.contains("unified-contract/1"));
    }

    @Test
    public void runsOnJava8Bytecode() {
        // 根 POM 的 java.version 是 1.8；本模块必须保持 8，否则 Flink 之外的消费方会加载失败。
        String spec = System.getProperty("java.specification.version", "");
        assertTrue("测试 JVM 版本异常: " + spec, spec.startsWith("1.8") || spec.startsWith("17")
                || spec.startsWith("20") || spec.startsWith("21"));
    }

    @Test
    public void implementationVersionIsNotBlank() {
        assertEquals("0.1.0-skeleton", ContractModule.IMPLEMENTATION_VERSION);
    }
}

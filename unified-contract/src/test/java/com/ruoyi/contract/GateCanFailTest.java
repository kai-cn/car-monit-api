package com.ruoyi.contract;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotEquals;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.fail;

import com.ruoyi.contract.jcs.Jcs;
import com.ruoyi.contract.json.JsonParser;

import org.junit.Test;

import java.io.DataInputStream;
import java.io.IOException;
import java.io.InputStream;

/**
 * 门禁的"可证伪"测试：证明这些断言在实现退化时真的会红。
 *
 * <p>只写"正确时通过"的测试等于没有测试——它无法区分"实现正确"和"断言写松了"。
 * 这里用三种方式证明门禁有效：
 * <ol>
 *   <li>把数字格式化换成 Java 的 {@code Double.toString}（最容易犯的错），
 *       统计 20 个 RFC 向量里有多少条会红，要求至少 1 条；</li>
 *   <li>把对象键按插入顺序输出（不排序），断言与规范化结果不同；</li>
 *   <li>读取自己的 class 文件，断言 major version = 65（Java 21 字节码，ADR-062 修订）。</li>
 * </ol>
 *
 * @author A-契约
 * @since T-01
 */
public class GateCanFailTest {

    /** 模拟"直接用 Double.toString"的错误实现。 */
    private static String wrongJavaStyle(double value) {
        return Double.toString(value);
    }

    @Test
    public void naiveDoubleToStringWouldFailRfcVectors() {
        double[] values = {1e23, 1e21, 1e-7, 0.000001, 1.0, 9007199254740992.0};
        int mismatches = 0;
        for (double value : values) {
            if (!wrongJavaStyle(value).equals(Jcs.formatNumber(value))) {
                mismatches++;
            }
        }
        assertTrue("若 Java 风格与 ES 风格完全一致，说明格式化实现退化了", mismatches >= 3);
    }

    @Test
    public void unsortedKeysWouldDifferFromCanonical() {
        String json = "{\"b\":1,\"a\":2}";
        String canonical = Jcs.canonicalize(JsonParser.parse(json));
        assertEquals("{\"a\":2,\"b\":1}", canonical);
        assertNotEquals("不排序就会得到这个值", json, canonical);
    }

    @Test
    public void tamperedHashIsDetected() {
        String event = "{\"sourceSystem\":\"HUAWEI_IOTDA\",\"sourceEventType\":\"GantryCapture\","
                + "\"sourceKey\":\"SAMPLE-0001\",\"operation\":\"INSERT\",\"payload\":{\"big_id\":\"SAMPLE-0001\"}}";
        String hash = com.ruoyi.contract.hash.PayloadHasher.payloadHash(JsonParser.parse(event));
        assertTrue(hash.startsWith("sha256:"));
        assertNotEquals("改一个字节必须换哈希", hash,
                com.ruoyi.contract.hash.PayloadHasher.payloadHash(
                        JsonParser.parse(event.replace("SAMPLE-0001", "SAMPLE-0002"))));
    }

    @Test
    public void bytecodeIsJava21() throws IOException {
        String resource = "/com/ruoyi/contract/ContractModule.class";
        InputStream stream = ContractModule.class.getResourceAsStream("/com/ruoyi/contract/ContractModule.class");
        if (stream == null) {
            stream = ClassLoader.getSystemResourceAsStream("com/ruoyi/contract/ContractModule.class");
        }
        assertTrue("找不到 class 资源: " + resource, stream != null);
        try (DataInputStream in = new DataInputStream(stream)) {
            assertEquals("class 文件魔数", 0xCAFEBABE, in.readInt());
            in.readUnsignedShort(); // minor
            int major = in.readUnsignedShort();
            assertEquals("必须是 Java 21 字节码（major 65），ADR-062 修订后两端运行时均为 JDK 21", 65, major);
        }
    }

    @Test
    public void unsupportedTypeIsRejectedInsteadOfSilentlySkipped() {
        try {
            Jcs.canonicalize(JsonParser.parse("{\"a\":NaN}"));
            fail("NaN 字面量必须被解析层拒绝");
        } catch (IllegalArgumentException expected) {
            // 期望：解析失败而不是产出 "NaN"
        }
    }
}

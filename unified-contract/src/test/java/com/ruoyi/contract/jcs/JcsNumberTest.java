package com.ruoyi.contract.jcs;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.fail;

import org.junit.Test;

/**
 * RFC 8785 附录 B 的数字向量。
 *
 * <p>这 20 个值的期望字面量来自 RFC 原文，且已用官方 {@code rfc8785} 包逐条核对。
 * <b>不要修改期望值来让测试变绿</b>：改这里等于改契约，Java/Python 两侧必须同步。
 *
 * <p>覆盖的坑：-0、最大双精度、2^53 边界、1e21/1e23 的定点/指数切换、
 * 1e-6/1e-7 的定点小数下界、以及需要 17 位有效数字才能往返的值。
 *
 * @author A-契约
 * @since T-01
 */
public class JcsNumberTest {

    /** RFC 8785 附录 B 的 IEEE-754 位模式 → 期望字面量。 */
    private static final long[][] VECTORS = {
            {0x0000000000000000L, 0},
            {0x8000000000000000L, 1},
            {0x3FF0000000000000L, 2},
            {0x7FEFFFFFFFFFFFFFL, 3},
            {0x4340000000000000L, 4},
            {0x4430000000000000L, 5},
            {0x44B52D02C7E14AF5L, 6},
            {0x44B52D02C7E14AF6L, 7},
            {0x44B52D02C7E14AF7L, 8},
            {0x444B1AE4D6E2EF4EL, 9},
            {0x444B1AE4D6E2EF4FL, 10},
            {0x444B1AE4D6E2EF50L, 11},
            {0x3EB0C6F7A0B5ED8DL, 12},
            {0x41B3DE4355555553L, 13},
            {0x41B3DE4355555554L, 14},
            {0x41B3DE4355555555L, 15},
            {0x41B3DE4355555556L, 16},
            {0x41B3DE4355555557L, 17},
            {0xBECBF647612F3696L, 18},
            {0x43143FF3C1CB0959L, 19},
    };

    /** 与 {@link #VECTORS} 下标一一对应的期望字面量。 */
    private static final String[] EXPECTED = {
            "0",
            "0",
            "1",
            "1.7976931348623157e+308",
            "9007199254740992",
            "295147905179352830000",
            "9.999999999999997e+22",
            "1e+23",
            "1.0000000000000001e+23",
            "999999999999999700000",
            "999999999999999900000",
            "1e+21",
            "0.000001",
            "333333333.3333332",
            "333333333.33333325",
            "333333333.3333333",
            "333333333.3333334",
            "333333333.33333343",
            "-0.0000033333333333333333",
            "1424953923781206.2",
    };

    @Test
    public void rfc8785AppendixBNumbers() {
        assertEquals("向量表长度不一致", VECTORS.length, EXPECTED.length);
        for (int i = 0; i < VECTORS.length; i++) {
            double value = Double.longBitsToDouble(VECTORS[i][0]);
            assertEquals("向量 #" + i + " bits=" + Long.toHexString(VECTORS[i][0]),
                    EXPECTED[i], Jcs.formatNumber(value));
        }
    }

    @Test
    public void zeroAndNegativeZeroBothRenderAsZero() {
        assertEquals("0", Jcs.formatNumber(0.0d));
        assertEquals("0", Jcs.formatNumber(-0.0d));
    }

    @Test
    public void nanAndInfinityAreRejected() {
        double[] bad = {Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY};
        for (double value : bad) {
            try {
                Jcs.formatNumber(value);
                fail("应拒绝 " + value);
            } catch (JcsException expected) {
                // 期望：JSON 不允许 NaN/Infinity
            }
        }
    }

    @Test
    public void esExponentBoundaries() {
        // n=21 仍是定点，n=22 转指数；n=-5 定点小数，n=-6 转指数
        assertEquals("1e+21", Jcs.formatNumber(1e21));
        assertEquals("1e+22", Jcs.formatNumber(1e22));
        assertEquals("0.000001", Jcs.formatNumber(1e-6));
        assertEquals("1e-7", Jcs.formatNumber(1e-7));
        assertEquals("0.1", Jcs.formatNumber(0.1));
    }

    @Test
    public void smallestSubnormalRoundTrips() {
        // 4.9e-324 是最小非零双精度，必须能往返且不被格式化成 0
        assertEquals("5e-324", Jcs.formatNumber(Double.MIN_VALUE));
        assertEquals(Double.MIN_VALUE, Double.parseDouble(Jcs.formatNumber(Double.MIN_VALUE)), 0.0d);
    }
}

package com.ruoyi.contract.jcs;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.fail;

import com.ruoyi.contract.json.JsonParseException;
import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;

import org.junit.Test;

/**
 * 结构、键序、字符串转义与解析严格性。
 *
 * <p>重点不是"能解析合法 JSON"，而是<b>非法输入必须失败</b>：一个宽容的解析器会让
 * 两侧对同一份坏数据给出不同判定，而对账只报哈希不一致。
 *
 * <p>键序测试里有一条是专门区分"UTF-16 code unit 排序"和"Unicode 码点排序"的：
 * 补充平面字符（😀，代理对 D83D DE00）按 UTF-16 排在 U+E000 之前，按码点却在其后。
 * 用错排序，含 emoji 的字段名会稳定错位——这种 bug 只在少数数据上出现，最难查。
 *
 * @author A-契约
 * @since T-01
 */
public class JcsStructureTest {

    private static String canon(String json) {
        return Jcs.canonicalize(JsonParser.parse(json));
    }

    @Test
    public void objectKeysAreSorted() {
        assertEquals("{\"a\":2,\"b\":1}", canon("{\"b\":1,\"a\":2}"));
        assertEquals("{\"a\":{\"c\":3,\"d\":4},\"b\":[1,2]}", canon("{\"b\":[1,2],\"a\":{\"d\":4,\"c\":3}}"));
    }

    @Test
    public void keysSortByUtf16CodeUnitNotCodePoint() {
        // U+000A(10) < U+20AC(8364)
        assertEquals("{\"\\n\":2,\"\u20ac\":1}", canon("{\"\u20ac\":1,\"\\n\":2}"));
        // 'e'(101) < 'é'(233)
        assertEquals("{\"e\":2,\"\u00e9\":1}", canon("{\"\u00e9\":1,\"e\":2}"));
        // 😀 = U+1F600，UTF-16 首单元 0xD83D < 0xE000；按码点排序会得到相反结果
        String emoji = "\uD83D\uDE00";
        String privateUse = "\uE000";
        assertEquals("{\"" + emoji + "\":1,\"" + privateUse + "\":2}",
                canon("{\"" + privateUse + "\":2,\"" + emoji + "\":1}"));
    }

    @Test
    public void stringsUseMinimalEscaping() {
        assertEquals("\"a\\\"b\"", canon("\"a\\\"b\""));
        assertEquals("\"a\\\\b\"", canon("\"a\\\\b\""));
        assertEquals("\"a\\bb\\fc\\nd\\re\\tf\"", canon("\"a\\bb\\fc\\nd\\re\\tf\""));
        // 控制字符用 \\u00xx 小写；非 ASCII 原样输出
        assertEquals("\"\\u0000\\u001f\"", canon("\"\\u0000\\u001f\""));
        assertEquals("\"\u4e2d\u6587\u00e9\"", canon("\"\u4e2d\u6587\u00e9\""));
    }

    @Test
    public void slashIsNotEscaped() {
        assertEquals("\"a/b\"", canon("\"a\\/b\""));
    }

    @Test
    public void nestedStructuresKeepArrayOrder() {
        assertEquals("{\"a\":[1,2,{\"z\":null}]}", canon("{\"a\":[1,2,{\"z\":null}]}"));
        assertEquals("[]", canon("[ ]"));
        assertEquals("{}", canon("{ }"));
        assertEquals("true", canon("true"));
        assertEquals("null", canon("null"));
    }

    @Test
    public void loneSurrogateIsRejected() {
        JsonValue value = JsonParser.parse("\"\\ud800\"");
        try {
            Jcs.canonicalize(value);
            fail("孤立高位代理必须拒绝，否则 UTF-8 编码会静默变成 '?'");
        } catch (JcsException expected) {
            assertTrue(expected.getMessage().contains("代理"));
        }
    }

    @Test
    public void nanCannotBeCanonicalized() {
        try {
            Jcs.canonicalize(JsonValue.of(Double.NaN));
            fail("NaN 必须拒绝");
        } catch (JcsException expected) {
            assertTrue(expected.getMessage().contains("NaN"));
        }
    }

    @Test
    public void parserRejectsMalformedInput() {
        String[] bad = {
                "{\"a\":1,}",
                "{\"a\":1} trailing",
                "01",
                "[1,]",
                "{a:1}",
                "\"unterminated",
                "\"tab\tinside\"",
                "NaN",
                "Infinity",
                "{\"a\" 1}",
        };
        for (String text : bad) {
            try {
                JsonParser.parse(text);
                fail("应拒绝非法 JSON: " + text);
            } catch (JsonParseException expected) {
                // 期望
            }
        }
    }

    @Test
    public void parserRejectsTooDeepNesting() {
        StringBuilder deep = new StringBuilder();
        for (int i = 0; i < 600; i++) {
            deep.append('[');
        }
        deep.append('1');
        for (int i = 0; i < 600; i++) {
            deep.append(']');
        }
        try {
            JsonParser.parse(deep.toString());
            fail("超过深度上限必须拒绝，否则会 StackOverflowError");
        } catch (JsonParseException expected) {
            assertTrue(expected.getMessage().contains("嵌套"));
        }
    }

    @Test
    public void numbersKeepDoubleSemantics() {
        // 1.0 与 1 在 JCS 里是同一个字面量；超过 2^53 的整数按双精度处理
        assertEquals("{\"a\":1}", canon("{\"a\":1.0}"));
        assertEquals("{\"a\":1}", canon("{\"a\":1e0}"));
        assertEquals("{\"a\":9007199254740992}", canon("{\"a\":9007199254740993}"));
    }
}

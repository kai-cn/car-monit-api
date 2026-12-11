package com.ruoyi.contract.jcs;

import com.ruoyi.contract.json.JsonValue;

import java.math.BigDecimal;
import java.math.MathContext;
import java.math.RoundingMode;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;

/**
 * RFC 8785 JSON Canonicalization Scheme（JCS）的 Java 8 实现。
 *
 * <p><b>权威实现在 Python</b>：{@code tools/unified-platform/jcs.py}。本类是它的逐行为
 * 移植，不是"另一套实现"。两侧任何差异都会让 {@code payloadHash} 对不上，而对账报出的
 * 只是"哈希不一致"，根因藏在数字格式化或键排序里——这是本模块存在的全部理由。
 *
 * <p><b>三条容易写错的规则</b>
 * <ol>
 *   <li><b>键排序按 UTF-16 code unit</b>，不是 Unicode 码点，也不是字典序。
 *       Java {@link String#compareTo} 逐 char 比较且 char 无符号，正好等价；
 *       用 {@code Collator} 或 {@code String.CASE_INSENSITIVE_ORDER} 都会错。</li>
 *   <li><b>数字按 ECMAScript {@code Number::toString}</b>：最短往返十进制 + ES 的
 *       定点/指数切换阈值（n ≤ 21 定点，n &gt; -6 定点小数）。直接用
 *       {@code Double.toString} 会得到 {@code 1.0E23}、{@code 1.0} 这类 Java 风格，
 *       与 Python 的 {@code 1e+23}、{@code 1} 不同。</li>
 *   <li><b>字符串最小转义</b>：只有 {@code " \} 与 7 个控制字符用短转义，其余控制字符
 *       用 {@code \\u00xx}（小写十六进制）；非 ASCII 原样输出为 UTF-8，不做 {@code \\u}
 *       转义。孤立代理必须拒绝，否则 UTF-8 编码会静默变成 {@code ?}。</li>
 * </ol>
 *
 * <p><b>数字算法</b>：Java 8 的 {@code Double.toString} 不保证最短（JDK-4511638，
 * JDK 19 才修）。这里不用它，而是对精确二进制值按 1..17 位有效数字做 HALF_EVEN 舍入，
 * 取第一个能往返的精度——这与 Python {@code repr} 的最短表示语义一致。
 *
 * @author A-契约
 * @since T-01
 */
public final class Jcs {

    /** ECMAScript 定点/指数切换上界：n ≤ 21 用定点。 */
    private static final int ES_FIXED_UPPER = 21;

    /** ECMAScript 定点小数下界：n &gt; -6 用定点小数。 */
    private static final int ES_FIXED_LOWER = -6;

    /** IEEE-754 双精度能保证往返的最大有效数字位数。 */
    private static final int MAX_SIGNIFICANT_DIGITS = 17;

    private static final char[] HEX = "0123456789abcdef".toCharArray();

    private Jcs() {
        // 工具类
    }

    /**
     * 返回 JCS 规范化后的 JSON 文本。
     *
     * @param value 值树，可为 {@code null}（等价 JSON null）
     * @return 规范化文本（UTF-16 Java 字符串，序列化时按 UTF-8 输出）
     * @throws JcsException 含 NaN/Infinity、非字符串键、孤立代理或超范围数字
     */
    public static String canonicalize(JsonValue value) {
        StringBuilder out = new StringBuilder(256);
        write(value, out);
        return out.toString();
    }

    /**
     * 规范化并编码为 UTF-8 字节，供哈希使用。
     *
     * @param value 值树
     * @return UTF-8 字节
     */
    public static byte[] canonicalBytes(JsonValue value) {
        return canonicalize(value).getBytes(java.nio.charset.Charset.forName("UTF-8"));
    }

    private static void write(JsonValue value, StringBuilder out) {
        if (value == null || value.isNull()) {
            out.append("null");
            return;
        }
        switch (value.type()) {
            case BOOLEAN:
                out.append(value.asBoolean() ? "true" : "false");
                return;
            case STRING:
                writeString(value.asString(), out);
                return;
            case NUMBER:
                out.append(formatNumber(value.asDouble()));
                return;
            case ARRAY:
                out.append('[');
                List<JsonValue> items = value.asArray();
                for (int i = 0; i < items.size(); i++) {
                    if (i > 0) {
                        out.append(',');
                    }
                    write(items.get(i), out);
                }
                out.append(']');
                return;
            case OBJECT:
                writeObject(value.asObject(), out);
                return;
            default:
                throw new JcsException("未知的 JSON 类型: " + value.type());
        }
    }

    private static void writeObject(Map<String, JsonValue> entries, StringBuilder out) {
        List<String> keys = new ArrayList<String>(entries.keySet());
        for (String key : keys) {
            if (key == null) {
                throw new JcsException("对象键必须是字符串");
            }
        }
        // String.compareTo 逐 UTF-16 code unit 无符号比较，等价于 JCS 要求的排序
        Collections.sort(keys);
        out.append('{');
        for (int i = 0; i < keys.size(); i++) {
            if (i > 0) {
                out.append(',');
            }
            String key = keys.get(i);
            writeString(key, out);
            out.append(':');
            write(entries.get(key), out);
        }
        out.append('}');
    }

    private static void writeString(String s, StringBuilder out) {
        out.append('"');
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            switch (c) {
                case '"':
                    out.append("\\\"");
                    continue;
                case '\\':
                    out.append("\\\\");
                    continue;
                case '\b':
                    out.append("\\b");
                    continue;
                case '\f':
                    out.append("\\f");
                    continue;
                case '\n':
                    out.append("\\n");
                    continue;
                case '\r':
                    out.append("\\r");
                    continue;
                case '\t':
                    out.append("\\t");
                    continue;
                default:
                    break;
            }
            if (c < 0x20) {
                appendUnicodeEscape(c, out);
                continue;
            }
            if (Character.isHighSurrogate(c)) {
                if (i + 1 < s.length() && Character.isLowSurrogate(s.charAt(i + 1))) {
                    out.append(c).append(s.charAt(i + 1));
                    i++;
                    continue;
                }
                throw new JcsException("字符串含孤立高位代理: U+" + hex4(c));
            }
            if (Character.isLowSurrogate(c)) {
                throw new JcsException("字符串含孤立低位代理: U+" + hex4(c));
            }
            out.append(c);
        }
        out.append('"');
    }

    private static void appendUnicodeEscape(char c, StringBuilder out) {
        out.append("\\u").append(hex4(c));
    }

    private static String hex4(char c) {
        char[] buf = new char[4];
        buf[0] = HEX[(c >> 12) & 0xF];
        buf[1] = HEX[(c >> 8) & 0xF];
        buf[2] = HEX[(c >> 4) & 0xF];
        buf[3] = HEX[c & 0xF];
        return new String(buf);
    }

    /**
     * 按 ECMAScript {@code Number::toString} 输出数字字面量。
     *
     * <p>算法：以二进制精确值为基准，从 1 位有效数字开始做 HALF_EVEN 舍入，
     * 第一个能解析回原值的精度即最短表示。Java 8 的 {@code Double.toString}
     * 在该版本不保证最短，不能直接借用。
     *
     * @param value 有限双精度
     * @return ES 风格字面量，如 {@code 0}、{@code -0.0000033333333333333333}、{@code 1e+23}
     * @throws JcsException NaN/Infinity
     */
    public static String formatNumber(double value) {
        if (Double.isNaN(value) || Double.isInfinite(value)) {
            throw new JcsException("JSON 不允许 NaN/Infinity");
        }
        if (value == 0.0d) {
            // 含 -0.0：ES 的 String(-0) 是 "0"
            return "0";
        }
        boolean negative = value < 0.0d;
        double abs = Math.abs(value);
        BigDecimal exact = new BigDecimal(abs);
        String digits = null;
        int exponent = 0;
        for (int precision = 1; precision <= MAX_SIGNIFICANT_DIGITS; precision++) {
            BigDecimal rounded = exact.round(new MathContext(precision, RoundingMode.HALF_EVEN));
            if (rounded.doubleValue() != abs) {
                continue;
            }
            BigDecimal stripped = rounded.stripTrailingZeros();
            digits = stripped.unscaledValue().toString();
            // value = unscaled × 10^(-scale)，与 Python Decimal.as_tuple 的 exponent 同义
            exponent = -stripped.scale();
            break;
        }
        if (digits == null) {
            throw new JcsException("无法得到最短往返表示: " + value);
        }
        return formatEs(digits, exponent, negative);
    }

    /**
     * 把"有效数字 + 十进制指数"渲染成 ES 风格字面量。
     *
     * <p>与 Python {@code jcs._es_number} 的分支一一对应，改这里必须同时改那边。
     *
     * @param digits   有效数字（无前导/尾随 0，除非值本身是 0）
     * @param exponent 十进制指数，值 = digits × 10^exponent
     * @param negative 是否为负
     * @return ES 字面量
     */
    static String formatEs(String digits, int exponent, boolean negative) {
        int k = digits.length();
        int n = exponent + k;
        String sign = negative ? "-" : "";
        if (k <= n && n <= ES_FIXED_UPPER) {
            return sign + digits + zeros(n - k);
        }
        if (0 < n && n <= ES_FIXED_UPPER) {
            return sign + digits.substring(0, n) + "." + digits.substring(n);
        }
        if (ES_FIXED_LOWER < n && n <= 0) {
            return sign + "0." + zeros(-n) + digits;
        }
        int exp = n - 1;
        String mantissa = digits.substring(0, 1) + (k > 1 ? "." + digits.substring(1) : "");
        return sign + mantissa + "e" + (exp >= 0 ? "+" : "-") + Math.abs(exp);
    }

    private static String zeros(int count) {
        if (count <= 0) {
            return "";
        }
        StringBuilder sb = new StringBuilder(count);
        for (int i = 0; i < count; i++) {
            sb.append('0');
        }
        return sb.toString();
    }
}

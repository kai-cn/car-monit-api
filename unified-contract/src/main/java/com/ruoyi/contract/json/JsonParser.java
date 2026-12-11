package com.ruoyi.contract.json;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 严格 RFC 8259 JSON 解析器，零依赖。
 *
 * <p><b>为什么自己写</b>：契约模块不得引入 Jackson/Gson（ADR-062）。消费方如果
 * 已经有解析好的结构，可以直接用 {@link JsonValue} 构造；本类只服务于两类场景：
 * 命令行对拍工具、以及没有 JSON 库的 Flink 作业侧。
 *
 * <p><b>与 Python {@code json.loads} 的差异（有意为之）</b>
 * <ul>
 *   <li>不接受 {@code NaN}/{@code Infinity} 字面量。Python 默认接受，但 RFC 8259
 *       不允许，JCS 也要求拒绝——在解析层拒绝比在规范化层拒绝更早暴露问题。</li>
 *   <li>不接受尾随逗号、注释、单引号。Python 同样不接受。</li>
 *   <li>数字一律转双精度。Python 对无小数点/指数的字面量保留 int，但 JCS 规范化
 *       时超过 2^53 仍会转 double，两条路径最终一致。</li>
 * </ul>
 *
 * <p><b>深度上限</b>：递归下降在恶意深嵌套输入上会 {@link StackOverflowError}，
 * 这是 Error 不是 Exception，调用方 catch 不住。这里显式限制 512 层，超限抛
 * {@link JsonParseException}。
 *
 * @author A-契约
 * @since T-01
 */
public final class JsonParser {

    /** 允许的最大嵌套深度。合同事件最深的 JSON Schema 也不到 20 层。 */
    private static final int MAX_DEPTH = 512;

    private final String text;
    private int pos;

    private JsonParser(String text) {
        this.text = text;
        this.pos = 0;
    }

    /**
     * 解析一个完整的 JSON 文本。
     *
     * @param text JSON 文本
     * @return 值树
     * @throws JsonParseException 语法错误、尾随内容或超出深度
     */
    public static JsonValue parse(String text) {
        if (text == null) {
            throw new JsonParseException("输入为 null", 0);
        }
        JsonParser parser = new JsonParser(text);
        parser.skipWhitespace();
        JsonValue value = parser.readValue(0);
        parser.skipWhitespace();
        if (!parser.atEnd()) {
            throw new JsonParseException("JSON 结束后还有多余内容", parser.pos);
        }
        return value;
    }

    private boolean atEnd() {
        return pos >= text.length();
    }

    private char peek() {
        if (atEnd()) {
            throw new JsonParseException("意外的输入结束", pos);
        }
        return text.charAt(pos);
    }

    private char next() {
        char c = peek();
        pos++;
        return c;
    }

    private void expect(char expected) {
        char actual = next();
        if (actual != expected) {
            throw new JsonParseException("期望 '" + expected + "'，实际 '" + actual + "'", pos - 1);
        }
    }

    private void skipWhitespace() {
        while (!atEnd()) {
            char c = text.charAt(pos);
            if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
                pos++;
            } else {
                break;
            }
        }
    }

    private JsonValue readValue(int depth) {
        if (depth > MAX_DEPTH) {
            throw new JsonParseException("嵌套超过 " + MAX_DEPTH + " 层", pos);
        }
        char c = peek();
        switch (c) {
            case '{':
                return readObject(depth);
            case '[':
                return readArray(depth);
            case '"':
                return JsonValue.of(readString());
            case 't':
                readLiteral("true");
                return JsonValue.of(true);
            case 'f':
                readLiteral("false");
                return JsonValue.of(false);
            case 'n':
                readLiteral("null");
                return JsonValue.ofNull();
            default:
                if (c == '-' || (c >= '0' && c <= '9')) {
                    return readNumber();
                }
                throw new JsonParseException("非法字符 '" + c + "'", pos);
        }
    }

    private void readLiteral(String literal) {
        if (pos + literal.length() > text.length()) {
            throw new JsonParseException("期望 " + literal, pos);
        }
        for (int i = 0; i < literal.length(); i++) {
            if (text.charAt(pos + i) != literal.charAt(i)) {
                throw new JsonParseException("期望 " + literal, pos);
            }
        }
        pos += literal.length();
    }

    private JsonValue readObject(int depth) {
        expect('{');
        Map<String, JsonValue> entries = new LinkedHashMap<String, JsonValue>();
        skipWhitespace();
        if (!atEnd() && peek() == '}') {
            pos++;
            return JsonValue.object(entries);
        }
        while (true) {
            skipWhitespace();
            if (atEnd() || peek() != '"') {
                throw new JsonParseException("对象的键必须是字符串", pos);
            }
            String key = readString();
            skipWhitespace();
            expect(':');
            skipWhitespace();
            entries.put(key, readValue(depth + 1));
            skipWhitespace();
            char c = next();
            if (c == ',') {
                continue;
            }
            if (c == '}') {
                return JsonValue.object(entries);
            }
            throw new JsonParseException("对象内期望 ',' 或 '}'，实际 '" + c + "'", pos - 1);
        }
    }

    private JsonValue readArray(int depth) {
        expect('[');
        List<JsonValue> items = new ArrayList<JsonValue>();
        skipWhitespace();
        if (!atEnd() && peek() == ']') {
            pos++;
            return JsonValue.array(items);
        }
        while (true) {
            skipWhitespace();
            items.add(readValue(depth + 1));
            skipWhitespace();
            char c = next();
            if (c == ',') {
                continue;
            }
            if (c == ']') {
                return JsonValue.array(items);
            }
            throw new JsonParseException("数组内期望 ',' 或 ']'，实际 '" + c + "'", pos - 1);
        }
    }

    private String readString() {
        expect('"');
        StringBuilder out = new StringBuilder();
        while (true) {
            char c = next();
            if (c == '"') {
                return out.toString();
            }
            if (c == '\\') {
                out.append(readEscape());
                continue;
            }
            if (c < 0x20) {
                // RFC 8259 §7：未转义的控制字符非法
                throw new JsonParseException("字符串含未转义控制字符 U+" + toHex(c), pos - 1);
            }
            out.append(c);
        }
    }

    private char readEscape() {
        char c = next();
        switch (c) {
            case '"':
                return '"';
            case '\\':
                return '\\';
            case '/':
                return '/';
            case 'b':
                return '\b';
            case 'f':
                return '\f';
            case 'n':
                return '\n';
            case 'r':
                return '\r';
            case 't':
                return '\t';
            case 'u':
                return readUnicodeEscape();
            default:
                throw new JsonParseException("非法转义 \\" + c, pos - 1);
        }
    }

    /**
     * 读取 {@code \\uXXXX}。
     *
     * <p>孤立代理不在这里拒绝：Python {@code json.loads} 会保留它，由 JCS 规范化
     * 阶段统一拒绝（{@code JcsException}）。两侧错误码才能对齐到 H001。
     */
    private char readUnicodeEscape() {
        if (pos + 4 > text.length()) {
            throw new JsonParseException("\\u 转义不足 4 位", pos);
        }
        int value = 0;
        for (int i = 0; i < 4; i++) {
            char c = text.charAt(pos + i);
            int digit = Character.digit(c, 16);
            if (digit < 0) {
                throw new JsonParseException("\\u 转义含非十六进制字符 '" + c + "'", pos + i);
            }
            value = (value << 4) | digit;
        }
        pos += 4;
        return (char) value;
    }

    private JsonValue readNumber() {
        int start = pos;
        if (!atEnd() && peek() == '-') {
            pos++;
        }
        if (atEnd()) {
            throw new JsonParseException("数字不完整", start);
        }
        char c = peek();
        if (c == '0') {
            pos++;
        } else if (c >= '1' && c <= '9') {
            while (!atEnd() && isAsciiDigit(text.charAt(pos))) {
                pos++;
            }
        } else {
            throw new JsonParseException("数字整数部分非法", pos);
        }
        if (!atEnd() && peek() == '.') {
            pos++;
            int fractionStart = pos;
            while (!atEnd() && isAsciiDigit(text.charAt(pos))) {
                pos++;
            }
            if (pos == fractionStart) {
                throw new JsonParseException("小数点后缺少数字", pos);
            }
        }
        if (!atEnd() && (peek() == 'e' || peek() == 'E')) {
            pos++;
            if (!atEnd() && (peek() == '+' || peek() == '-')) {
                pos++;
            }
            int expStart = pos;
            while (!atEnd() && isAsciiDigit(text.charAt(pos))) {
                pos++;
            }
            if (pos == expStart) {
                throw new JsonParseException("指数部分缺少数字", pos);
            }
        }
        String token = text.substring(start, pos);
        try {
            return JsonValue.of(Double.parseDouble(token));
        } catch (NumberFormatException e) {
            throw new JsonParseException("数字无法解析: " + token, start);
        }
    }

    private static boolean isAsciiDigit(char c) {
        return c >= '0' && c <= '9';
    }

    private static String toHex(char c) {
        String hex = Integer.toHexString(c).toUpperCase();
        while (hex.length() < 4) {
            hex = "0" + hex;
        }
        return hex;
    }
}

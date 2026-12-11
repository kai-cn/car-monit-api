package com.ruoyi.contract.json;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 不可变 JSON 值树，零依赖的跨运行时数据载体。
 *
 * <p><b>为什么不用 Jackson/Gson</b>：本模块要同时被 Spring Boot 2.7（JDK 8）与
 * Flink 2.2（JDK 17）加载，任何三方依赖都会被带进对方的 classpath。契约模块的
 * 依赖纪律是 ADR-062 的硬约束，不是"尽量少"。
 *
 * <p><b>数字只有一种类型</b>：RFC 8785 规定 JSON 数字按 IEEE-754 双精度处理，
 * 因此这里不区分 int/long/BigDecimal，统一存 {@code double}。这与权威实现
 * {@code tools/unified-platform/jcs.py} 的行为一致：超过 2^53 的整数在两侧
 * 都会被转成双精度，不会出现"Java 精确、Python 不精确"的分叉。
 *
 * <p><b>对象保持插入顺序</b>：规范化时按 UTF-16 code unit 重排，但校验器需要
 * 保留原始顺序做可读的错误定位。用 {@link LinkedHashMap} 而不是 {@code HashMap}，
 * 否则同一份输入两次运行可能产生不同的错误顺序，测试会随机红。
 *
 * @author A-契约
 * @since T-01
 */
public final class JsonValue {

    /** JSON 的六种值类型。 */
    public enum Type {
        OBJECT, ARRAY, STRING, NUMBER, BOOLEAN, NULL
    }

    private static final JsonValue NULL = new JsonValue(Type.NULL, null);
    private static final JsonValue TRUE = new JsonValue(Type.BOOLEAN, Boolean.TRUE);
    private static final JsonValue FALSE = new JsonValue(Type.BOOLEAN, Boolean.FALSE);

    private final Type type;
    private final Object value;

    private JsonValue(Type type, Object value) {
        this.type = type;
        this.value = value;
    }

    public static JsonValue ofNull() {
        return NULL;
    }

    public static JsonValue of(boolean b) {
        return b ? TRUE : FALSE;
    }

    public static JsonValue of(double d) {
        return new JsonValue(Type.NUMBER, Double.valueOf(d));
    }

    public static JsonValue of(String s) {
        if (s == null) {
            return NULL;
        }
        return new JsonValue(Type.STRING, s);
    }

    public static JsonValue object(Map<String, JsonValue> entries) {
        if (entries == null) {
            return new JsonValue(Type.OBJECT, Collections.<String, JsonValue>emptyMap());
        }
        return new JsonValue(Type.OBJECT,
                Collections.unmodifiableMap(new LinkedHashMap<String, JsonValue>(entries)));
    }

    public static JsonValue array(List<JsonValue> items) {
        if (items == null) {
            return new JsonValue(Type.ARRAY, Collections.<JsonValue>emptyList());
        }
        return new JsonValue(Type.ARRAY, Collections.unmodifiableList(new ArrayList<JsonValue>(items)));
    }

    public Type type() {
        return type;
    }

    public boolean isObject() {
        return type == Type.OBJECT;
    }

    public boolean isArray() {
        return type == Type.ARRAY;
    }

    public boolean isString() {
        return type == Type.STRING;
    }

    public boolean isNumber() {
        return type == Type.NUMBER;
    }

    public boolean isBoolean() {
        return type == Type.BOOLEAN;
    }

    public boolean isNull() {
        return type == Type.NULL;
    }

    /** @return 对象成员；非对象返回空 Map（调用方应先判类型） */
    @SuppressWarnings("unchecked")
    public Map<String, JsonValue> asObject() {
        if (type != Type.OBJECT) {
            return Collections.emptyMap();
        }
        return (Map<String, JsonValue>) value;
    }

    /** @return 数组元素；非数组返回空 List */
    @SuppressWarnings("unchecked")
    public List<JsonValue> asArray() {
        if (type != Type.ARRAY) {
            return Collections.emptyList();
        }
        return (List<JsonValue>) value;
    }

    /** @return 字符串值；非字符串返回 {@code null}，避免调用方被异常打断校验流程 */
    public String asString() {
        return type == Type.STRING ? (String) value : null;
    }

    /** @return 数值；非数值返回 {@link Double#NaN}，调用方用 {@link #isNumber()} 判定 */
    public double asDouble() {
        return type == Type.NUMBER ? ((Double) value).doubleValue() : Double.NaN;
    }

    /** @return 布尔值；非布尔返回 {@code false} */
    public boolean asBoolean() {
        return type == Type.BOOLEAN && ((Boolean) value).booleanValue();
    }

    /**
     * 取对象成员。
     *
     * @param name 成员名
     * @return 成员值；不存在或本值不是对象时返回 {@code null}
     */
    public JsonValue get(String name) {
        return asObject().get(name);
    }

    public boolean has(String name) {
        return asObject().containsKey(name);
    }

    public int size() {
        if (type == Type.OBJECT) {
            return asObject().size();
        }
        if (type == Type.ARRAY) {
            return asArray().size();
        }
        return 0;
    }

    @Override
    public String toString() {
        // 仅用于调试与错误信息，不保证是合法 JSON（数字用 Double.toString）
        return "JsonValue(" + type + ")";
    }
}

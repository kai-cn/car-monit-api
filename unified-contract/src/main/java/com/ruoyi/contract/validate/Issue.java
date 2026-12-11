package com.ruoyi.contract.validate;

/**
 * 校验问题：规则码 + 级别 + 可定位消息。
 *
 * <p>规则码与 {@code tools/unified-platform/validate_events.py} 完全同名同义。
 * <b>不要新增自己的码</b>：两侧码表一旦分叉，对账报告就没法逐条比对，只能人工看消息。
 *
 * <p>级别只有两种，语义不能混：
 * <ul>
 *   <li>{@code error}：拒收。收了会污染下游，且 Silver 修不回来。</li>
 *   <li>{@code warn}：收下并计数。Bronze 保真，问题留痕，Silver 再打标。</li>
 * </ul>
 *
 * @author A-契约
 * @since T-01
 */
public final class Issue {

    /** 级别。 */
    public enum Level {
        ERROR, WARN
    }

    private final String code;
    private final Level level;
    private final String message;
    private final String path;

    public Issue(String code, Level level, String message, String path) {
        this.code = code;
        this.level = level;
        this.message = message;
        this.path = path == null ? "" : path;
    }

    public static Issue error(String code, String message) {
        return new Issue(code, Level.ERROR, message, "");
    }

    public static Issue error(String code, String message, String path) {
        return new Issue(code, Level.ERROR, message, path);
    }

    public static Issue warn(String code, String message, String path) {
        return new Issue(code, Level.WARN, message, path);
    }

    public String code() {
        return code;
    }

    public Level level() {
        return level;
    }

    public String message() {
        return message;
    }

    public String path() {
        return path;
    }

    public boolean isError() {
        return level == Level.ERROR;
    }

    @Override
    public String toString() {
        return level + " " + code + " " + (path.isEmpty() ? "" : path + ": ") + message;
    }
}

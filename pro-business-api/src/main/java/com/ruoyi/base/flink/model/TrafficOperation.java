package com.ruoyi.base.flink.model;

/**
 * 源流水操作类型。
 *
 * <p>标准事件没有该字段时按 {@link #UPSERT} 处理；Debezium 的 c/r/u/d 与旧信封的
 * INSERT/UPDATE/DELETE 统一映射到这里。</p>
 */
public enum TrafficOperation {
    UPSERT,
    INSERT,
    UPDATE,
    DELETE;

    public static TrafficOperation fromCode(String code) {
        if (code == null || code.trim().isEmpty()) {
            return UPSERT;
        }
        String value = code.trim().toUpperCase();
        if ("C".equals(value) || "R".equals(value) || "INSERT".equals(value) || "I".equals(value)) {
            return INSERT;
        }
        if ("U".equals(value) || "UPDATE".equals(value)) {
            return UPDATE;
        }
        if ("D".equals(value) || "DELETE".equals(value)) {
            return DELETE;
        }
        return UPSERT;
    }

    public boolean isDelete() {
        return this == DELETE;
    }
}

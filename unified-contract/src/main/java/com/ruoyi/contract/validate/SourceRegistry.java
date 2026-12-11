package com.ruoyi.contract.validate;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 来源注册表的内存视图（{@code sourceSystem.sourceEventType -> SourceSpec}）。
 *
 * <p>不可变：注册表在进程生命周期内不变，改注册表意味着改契约，必须重启而不是热改。
 *
 * @author A-契约
 * @since T-01
 */
public final class SourceRegistry {

    private final Map<String, SourceSpec> byKey;

    public SourceRegistry(Map<String, SourceSpec> sources) {
        Map<String, SourceSpec> copy = new LinkedHashMap<String, SourceSpec>();
        if (sources != null) {
            copy.putAll(sources);
        }
        this.byKey = Collections.unmodifiableMap(copy);
    }

    /**
     * @param sourceSystem    来源系统
     * @param sourceEventType 来源事件类型
     * @return 规格；未登记返回 {@code null}（对应规则 S003）
     */
    public SourceSpec find(String sourceSystem, String sourceEventType) {
        if (sourceSystem == null || sourceEventType == null) {
            return null;
        }
        return byKey.get(sourceSystem + "." + sourceEventType);
    }

    public int size() {
        return byKey.size();
    }
}

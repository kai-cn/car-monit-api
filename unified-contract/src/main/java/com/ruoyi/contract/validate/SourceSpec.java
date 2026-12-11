package com.ruoyi.contract.validate;

import java.util.Collections;
import java.util.List;

/**
 * 单个来源的能力描述，来自附录 D 来源注册表。
 *
 * <p>校验器<b>不自己读文件</b>：注册表加载属于调用方（API 启动、Flink 作业、CLI），
 * 这样契约模块保持零 I/O、可在单测里注入任意来源，也避免在 Flink TaskManager 里
 * 反复读同一个 JSON。
 *
 * <p>字段刻意只保留校验真正需要的：主键列与编码方式（推 sourceKey）、支持的操作
 * （E007）、时区（T006）、车牌列（P001/P002）。其余注册表信息（topic、保留期）
 * 与信封校验无关，放进来只会让两个运行时的字段口径继续分叉。
 *
 * @author A-契约
 * @since T-01
 */
public final class SourceSpec {

    private final String sourceSystem;
    private final String sourceEventType;
    private final List<String> primaryKeyColumns;
    private final boolean rawKeyEncoding;
    private final List<String> supportedOperations;
    private final String timezone;
    private final String plateColumn;

    /**
     * @param sourceSystem        来源系统，如 {@code HUAWEI_IOTDA}
     * @param sourceEventType     来源事件类型，如 {@code GantryCapture}
     * @param primaryKeyColumns   主键列（payload 内字段名）
     * @param rawKeyEncoding      true=单列直接取值；false=按 {@code c=v} 排序拼接
     * @param supportedOperations 该来源支持的操作
     * @param timezone            业务时区（IANA 名）
     * @param plateColumn         车牌列，可为 {@code null}
     */
    public SourceSpec(String sourceSystem,
                      String sourceEventType,
                      List<String> primaryKeyColumns,
                      boolean rawKeyEncoding,
                      List<String> supportedOperations,
                      String timezone,
                      String plateColumn) {
        this.sourceSystem = sourceSystem;
        this.sourceEventType = sourceEventType;
        this.primaryKeyColumns = primaryKeyColumns == null
                ? Collections.<String>emptyList()
                : Collections.unmodifiableList(primaryKeyColumns);
        this.rawKeyEncoding = rawKeyEncoding;
        this.supportedOperations = supportedOperations == null
                ? Collections.<String>emptyList()
                : Collections.unmodifiableList(supportedOperations);
        this.timezone = timezone;
        this.plateColumn = plateColumn;
    }

    public String sourceSystem() {
        return sourceSystem;
    }

    public String sourceEventType() {
        return sourceEventType;
    }

    public List<String> primaryKeyColumns() {
        return primaryKeyColumns;
    }

    public boolean rawKeyEncoding() {
        return rawKeyEncoding;
    }

    public List<String> supportedOperations() {
        return supportedOperations;
    }

    public String timezone() {
        return timezone;
    }

    public String plateColumn() {
        return plateColumn;
    }

    /** @return {@code sourceSystem.sourceEventType}，与注册表键一致 */
    public String key() {
        return sourceSystem + "." + sourceEventType;
    }
}

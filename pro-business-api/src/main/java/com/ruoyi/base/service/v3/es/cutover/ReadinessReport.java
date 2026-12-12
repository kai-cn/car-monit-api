package com.ruoyi.base.service.v3.es.cutover;

import tools.jackson.databind.PropertyNamingStrategies;
import tools.jackson.databind.annotation.JsonNaming;

import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * readiness 报告——<b>字段名以 Python 生产方为准</b>。
 *
 * <p>报告由 {@code tools/unified-platform/es_cutover.py readiness} 生成，那边是
 * snake_case 且把计数与 REBUILD 域放在嵌套对象里。Java 侧曾按"好看的驼峰 + 平铺"
 * 设计过一版，结果真实报告贴进来时 {@code sourceCount}/{@code domains} 全是 0 和空——
 * 门禁<b>看起来在跑，实际什么都没查</b>。这类"绿着的假门禁"比没有门禁更危险，
 * 所以这里按生产方的结构落，并用真实样本做解析测试。
 *
 * @param ok            总体结论
 * @param attestedBy    签字人（{@code attested_by}）。空值一律拒绝
 * @param mappingVersion 模板版本（{@code mapping_version}）
 * @param alias         读别名
 * @param target        目标索引
 * @param generatedAt   生成时刻（{@code generated_at}，Python 侧字段名）
 * @param counts        源/目标文档数
 * @param rebuildDomain REBUILD 域就绪情况
 * @param aliasBefore   切换前别名指向的索引（{@code alias_before}）
 */
@JsonNaming(PropertyNamingStrategies.SnakeCaseStrategy.class)
public record ReadinessReport(
        boolean ok,
        String attestedBy,
        String mappingVersion,
        String alias,
        String target,
        Instant generatedAt,
        Counts counts,
        RebuildDomain rebuildDomain,
        List<String> aliasBefore) {

    /** {@code {"source": n, "target": n}} */
    @JsonNaming(PropertyNamingStrategies.SnakeCaseStrategy.class)
    public record Counts(long source, long target) {
    }

    /** {@code {"stale_docs": n}} */
    @JsonNaming(PropertyNamingStrategies.SnakeCaseStrategy.class)
    public record RebuildDomain(long staleDocs) {
    }

    /** 分域就绪（由 {@link #rebuildDomain} 投影而来，保持门禁侧的调用形状）。 */
    public record Domain(String domain, long staleDocs) {
    }

    public ReadinessReport {
        aliasBefore = aliasBefore == null ? List.of() : List.copyOf(aliasBefore);
    }

    public long sourceCount() {
        return counts == null ? 0 : counts.source();
    }

    public long targetCount() {
        return counts == null ? 0 : counts.target();
    }

    public List<Domain> domains() {
        if (rebuildDomain == null) {
            return List.of();
        }
        return List.of(new Domain("REBUILD", rebuildDomain.staleDocs()));
    }

    /**
     * 切换要移除的旧索引。
     *
     * <p>优先用报告里的 {@code alias_before}，而不是另开一个 {@code source} 字段：
     * Python 侧根本没有 {@code source}，靠"没传就只 add"会留下<b>两个索引同时挂在别名上</b>，
     * 查询结果直接翻倍。没有 alias_before 时才退回 {@code source}。
     */
    public String effectiveSource() {
        Set<String> others = new LinkedHashSet<String>();
        for (String index : aliasBefore) {
            if (index != null && !index.isBlank() && !index.equals(target)) {
                others.add(index);
            }
        }
        if (others.size() == 1) {
            return others.iterator().next();
        }
        return null;
    }

    /** 别名当前挂着的、除目标之外的索引数；&gt;1 说明需要人工先清理，不能自动切。 */
    public List<String> ambiguousSources() {
        List<String> others = new ArrayList<String>();
        for (String index : aliasBefore) {
            if (index != null && !index.isBlank() && !index.equals(target)) {
                others.add(index);
            }
        }
        return others;
    }

    public boolean olderThan(Duration maxAge, Instant now) {
        return generatedAt == null || Duration.between(generatedAt, now).compareTo(maxAge) > 0;
    }

    public Map<String, Object> summary() {
        return Map.of(
                "alias", String.valueOf(alias),
                "target", String.valueOf(target),
                "sourceCount", sourceCount(),
                "targetCount", targetCount(),
                "generatedAt", String.valueOf(generatedAt));
    }
}

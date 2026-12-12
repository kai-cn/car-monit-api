package com.ruoyi.base.service.v3.es.cutover;

import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;

/**
 * activate 门禁：报告不合格就<b>不切</b>，别名保持原样。
 *
 * <p>六条规则，缺一条就会出一次真实的翻车：
 * <ol>
 *   <li>报告存在——没有报告就是"我觉得可以切"；</li>
 *   <li>{@code ok=true}——脚本自己判过一遍，这里不重算，只认结论；</li>
 *   <li>{@code attested_by} 非空——切换是人的决定，必须有人认账；</li>
 *   <li>{@code mapping_version} 非空——版本对不上时，查出来的字段会静默缺列；</li>
 *   <li>REBUILD 域 {@code stale_docs=0}——旧 mapping 的文档留在新索引里，查询会漏；</li>
 *   <li>文档数不得显著少于源——别名指向一个只有 30% 数据的索引，是最常见的翻车方式。</li>
 * </ol>
 *
 * <p>另加一条"报告时效"：30 分钟前的报告不能用来切。回灌结果会随时间失效
 * （新数据持续进来但没进目标索引），拿旧报告切换等于切到一个越来越旧的索引。
 */
public class ActivationGate {

    /** 目标索引文档数允许比源少这么多（回灌期间的增量会造成少量偏差）。 */
    private static final double COUNT_TOLERANCE = 0.005;

    private final Duration maxReportAge;

    public ActivationGate(Duration maxReportAge) {
        this.maxReportAge = maxReportAge;
    }

    public ActivationGate() {
        this(Duration.ofMinutes(30));
    }

    /**
     * @return 问题清单；空表示放行
     */
    public List<String> evaluate(ReadinessReport report, String alias, String target, Instant now) {
        List<String> problems = new ArrayList<String>();
        if (report == null) {
            problems.add("缺少 readiness 报告：activate 必须带报告，不能凭'ES 能连上'就切");
            return problems;
        }
        if (!report.ok()) {
            problems.add("readiness 报告 ok=false");
        }
        if (isBlank(report.attestedBy())) {
            problems.add("readiness 报告缺少 attested_by：没人签字的切换不许执行");
        }
        if (isBlank(report.mappingVersion())) {
            problems.add("readiness 报告缺少 mapping_version");
        }
        if (!equalsIgnoreNull(report.alias(), alias)) {
            problems.add("报告 alias=" + report.alias() + " 与请求 alias=" + alias + " 不一致");
        }
        if (!equalsIgnoreNull(report.target(), target)) {
            problems.add("报告 target=" + report.target() + " 与请求 target=" + target + " 不一致");
        }
        if (report.olderThan(maxReportAge, now)) {
            problems.add("readiness 报告已过期（超过 " + maxReportAge.toMinutes() + " 分钟），请重新生成");
        }

        for (ReadinessReport.Domain domain : report.domains()) {
            if ("REBUILD".equalsIgnoreCase(domain.domain()) && domain.staleDocs() > 0) {
                problems.add("REBUILD 域仍有 " + domain.staleDocs() + " 条 stale_docs，必须先回灌完");
            }
        }

        // 别名当前挂着多个索引时不能自动切：remove 只能写一个 index，
        // 漏掉的那个会和 target 一起留在别名上，查询结果直接翻倍。
        List<String> others = report.ambiguousSources();
        if (others.size() > 1) {
            problems.add("别名 " + alias + " 当前指向多个索引 " + others + "，需先人工清理再切换");
        }

        if (report.sourceCount() > 0) {
            long allowedGap = (long) Math.ceil(report.sourceCount() * COUNT_TOLERANCE);
            long gap = report.sourceCount() - report.targetCount();
            if (gap > allowedGap) {
                problems.add("目标索引文档数 " + report.targetCount() + " 比源 " + report.sourceCount()
                        + " 少 " + gap + "（容差 " + allowedGap + "）");
            }
        }
        return problems;
    }

    private static boolean isBlank(String value) {
        return value == null || value.isBlank();
    }

    private static boolean equalsIgnoreNull(String left, String right) {
        return left == null ? right == null : left.equals(right);
    }
}

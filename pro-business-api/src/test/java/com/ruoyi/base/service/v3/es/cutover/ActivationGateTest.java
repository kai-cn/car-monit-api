package com.ruoyi.base.service.v3.es.cutover;

import static org.assertj.core.api.Assertions.assertThat;

import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import tools.jackson.databind.ObjectMapper;

/**
 * activate 门禁：每条规则都要能单独把切换拦下来。
 *
 * <p>这些规则各自对应一次真实事故：无签字切换、版本不一致、REBUILD 域没清干净、
 * 别名指向只有三成数据的索引、拿半小时前的报告去切、别名还挂着两个索引。
 *
 * <p>最后一组用例是<b>跨语言</b>的：直接解析 Python 侧生成的真实报告 JSON。
 * 没有它，字段名一旦对不上，门禁会"全绿但什么都没查"。
 */
class ActivationGateTest {

    private static final String ALIAS = "traffic-read";
    private static final String TARGET = "traffic_v2";
    private static final String SOURCE = "traffic_v1";

    private final ActivationGate gate = new ActivationGate(Duration.ofMinutes(30));

    private static ReadinessReport report(boolean ok, String attestedBy, String mappingVersion,
                                          long sourceCount, long targetCount,
                                          long staleDocs, List<String> aliasBefore) {
        return new ReadinessReport(ok, attestedBy, mappingVersion, ALIAS, TARGET, Instant.now(),
                new ReadinessReport.Counts(sourceCount, targetCount),
                new ReadinessReport.RebuildDomain(staleDocs), aliasBefore);
    }

    private static ReadinessReport good() {
        return report(true, "张工/E1234", "mapping-v3", 1_000_000, 1_000_000, 0, List.of(SOURCE));
    }

    @Test
    @DisplayName("合格报告放行")
    void goodReportPasses() {
        assertThat(gate.evaluate(good(), ALIAS, TARGET, Instant.now())).isEmpty();
    }

    @Test
    @DisplayName("没有报告 → 拒")
    void missingReportRejected() {
        assertThat(gate.evaluate(null, ALIAS, TARGET, Instant.now()))
                .anyMatch(p -> p.contains("缺少 readiness 报告"));
    }

    @Test
    @DisplayName("ok=false → 拒")
    void notOkRejected() {
        ReadinessReport bad = report(false, "张工", "mapping-v3", 100, 100, 0, List.of(SOURCE));
        assertThat(gate.evaluate(bad, ALIAS, TARGET, Instant.now())).anyMatch(p -> p.contains("ok=false"));
    }

    @Test
    @DisplayName("没有签字人 → 拒（没人认账的切换不许执行）")
    void missingAttestationRejected() {
        ReadinessReport bad = report(true, "  ", "mapping-v3", 100, 100, 0, List.of(SOURCE));
        assertThat(gate.evaluate(bad, ALIAS, TARGET, Instant.now()))
                .anyMatch(p -> p.contains("attested_by"));
    }

    @Test
    @DisplayName("缺 mapping_version → 拒（字段会静默缺列）")
    void missingMappingVersionRejected() {
        ReadinessReport bad = report(true, "张工", null, 100, 100, 0, List.of(SOURCE));
        assertThat(gate.evaluate(bad, ALIAS, TARGET, Instant.now()))
                .anyMatch(p -> p.contains("mapping_version"));
    }

    @Test
    @DisplayName("REBUILD 域 stale_docs>0 → 拒")
    void rebuildDomainNotCleanRejected() {
        ReadinessReport bad = report(true, "张工", "mapping-v3", 100, 100, 42, List.of(SOURCE));
        assertThat(gate.evaluate(bad, ALIAS, TARGET, Instant.now()))
                .anyMatch(p -> p.contains("REBUILD") && p.contains("42"));
    }

    @Test
    @DisplayName("目标文档数显著少于源 → 拒（别名指向只有三成数据的索引）")
    void targetTooSmallRejected() {
        ReadinessReport bad = report(true, "张工", "mapping-v3", 1_000_000, 300_000, 0, List.of(SOURCE));
        assertThat(gate.evaluate(bad, ALIAS, TARGET, Instant.now()))
                .anyMatch(p -> p.contains("少 700000"));
    }

    @Test
    @DisplayName("容差内的少量差异放行（回灌期间的增量）")
    void smallGapPasses() {
        ReadinessReport slightlyBehind = report(true, "张工", "mapping-v3", 1_000_000, 999_000, 0, List.of(SOURCE));
        assertThat(gate.evaluate(slightlyBehind, ALIAS, TARGET, Instant.now())).isEmpty();
    }

    @Test
    @DisplayName("报告过期 → 拒（旧报告会切到越来越旧的索引）")
    void staleReportRejected() {
        ReadinessReport old = new ReadinessReport(true, "张工", "mapping-v3", ALIAS, TARGET,
                Instant.now().minus(Duration.ofMinutes(45)),
                new ReadinessReport.Counts(100, 100), new ReadinessReport.RebuildDomain(0), List.of(SOURCE));
        assertThat(gate.evaluate(old, ALIAS, TARGET, Instant.now()))
                .anyMatch(p -> p.contains("已过期"));
    }

    @Test
    @DisplayName("报告与请求的 alias/target 不一致 → 拒（防止拿 A 的报告切 B）")
    void mismatchRejected() {
        ReadinessReport report = good();
        assertThat(gate.evaluate(report, "other-alias", TARGET, Instant.now()))
                .anyMatch(p -> p.contains("alias"));
        assertThat(gate.evaluate(report, ALIAS, "traffic_v3", Instant.now()))
                .anyMatch(p -> p.contains("target"));
    }

    @Test
    @DisplayName("别名还挂着多个索引 → 拒（remove 只能写一个，漏掉的会一起留在别名上）")
    void ambiguousAliasRejected() {
        ReadinessReport bad = report(true, "张工", "mapping-v3", 100, 100, 0,
                List.of("traffic_v0", SOURCE));

        assertThat(gate.evaluate(bad, ALIAS, TARGET, Instant.now()))
                .anyMatch(p -> p.contains("多个索引"));
    }

    @Test
    @DisplayName("一次请求切完：remove+add 在同一个 actions 里")
    void planIsAtomic() {
        Map<String, Object> body = CutoverService.plan(ALIAS, TARGET, SOURCE);

        assertThat(CutoverService.isAtomicSwap(body)).isTrue();
        assertThat(body.get("actions")).asList().hasSize(2);
        String json = body.toString();
        assertThat(json).contains("remove").contains("add").contains(SOURCE).contains(TARGET);
    }

    @Test
    @DisplayName("首次切换（别名还没有旧索引）只发 add")
    void firstCutoverHasOnlyAdd() {
        Map<String, Object> body = CutoverService.plan(ALIAS, TARGET, null);

        assertThat(body.get("actions")).asList().hasSize(1);
        assertThat(body.toString()).contains("add").doesNotContain("remove");
    }

    @Test
    @DisplayName("门禁不过 → 一个请求都不发，别名不动")
    void rejectedReportNeverTouchesAlias() {
        List<Map<String, Object>> calls = new ArrayList<Map<String, Object>>();
        CutoverService service = new CutoverService(gate, calls::add);

        CutoverService.Result result = service.activate(ALIAS, TARGET, null);

        assertThat(result.activated()).isFalse();
        assertThat(result.problems()).isNotEmpty();
        assertThat(calls).as("被拒绝时不得发出任何 _aliases 请求").isEmpty();
    }

    @Test
    @DisplayName("门禁通过 → 恰好一次请求，且请求体是原子切换")
    void acceptedReportSwapsOnce() {
        List<Map<String, Object>> calls = new ArrayList<Map<String, Object>>();
        CutoverService service = new CutoverService(gate, calls::add);

        CutoverService.Result result = service.activate(ALIAS, TARGET, good());

        assertThat(result.activated()).isTrue();
        assertThat(calls).hasSize(1);
        assertThat(CutoverService.isAtomicSwap(calls.get(0))).isTrue();
        assertThat(calls.get(0).toString()).contains(SOURCE).contains(TARGET);
    }

    // ------------------------------------------------------------------
    // 跨语言：解析 Python 侧真实生成的报告
    // ------------------------------------------------------------------

    /** 与 {@code es_cutover.py readiness} 输出逐字一致的样本（snake_case + 嵌套）。 */
    private static final String PYTHON_REPORT = """
            {
              "alias": "traffic-read",
              "target": "traffic_v2",
              "generated_at": "2026-12-12T08:00:00+00:00",
              "mapping_version": "mapping-v3",
              "counts": {"source": 1000000, "target": 999500},
              "target_meta": {"engine": "new"},
              "alias_before": ["traffic_v1"],
              "rebuild_domain": {"stale_docs": 0},
              "payload_hash": {"sampled": 200, "matched": 200},
              "attested_by": "张工/E1234",
              "ok": true,
              "problems": []
            }
            """;

    @Test
    @DisplayName("能解析 Python 报告：计数、REBUILD 域、旧索引都对得上")
    void parsesPythonReport() {
        ReadinessReport report = new ObjectMapper().readValue(PYTHON_REPORT, ReadinessReport.class);

        assertThat(report.ok()).isTrue();
        assertThat(report.attestedBy()).isEqualTo("张工/E1234");
        assertThat(report.mappingVersion()).isEqualTo("mapping-v3");
        assertThat(report.sourceCount()).isEqualTo(1_000_000);
        assertThat(report.targetCount()).isEqualTo(999_500);
        assertThat(report.domains()).singleElement()
                .satisfies(d -> {
                    assertThat(d.domain()).isEqualTo("REBUILD");
                    assertThat(d.staleDocs()).isZero();
                });
        assertThat(report.effectiveSource()).isEqualTo("traffic_v1");
        assertThat(report.generatedAt()).isEqualTo(Instant.parse("2026-12-12T08:00:00Z"));
    }

    @Test
    @DisplayName("Python 报告能直接过门禁（字段名对不上的话这里必红）")
    void pythonReportPassesGate() {
        ReadinessReport report = new ObjectMapper().readValue(PYTHON_REPORT, ReadinessReport.class);

        assertThat(gate.evaluate(report, ALIAS, TARGET, Instant.parse("2026-12-12T08:10:00Z")))
                .as("真实报告必须能过：字段名错位会让门禁永远绿但什么都没查")
                .isEmpty();
    }

    @Test
    @DisplayName("Python 报告里 stale_docs>0 会被拦住（证明嵌套字段真的读到了）")
    void pythonReportWithStaleDocsIsBlocked() {
        ReadinessReport report = new ObjectMapper().readValue(
                PYTHON_REPORT.replace("\"stale_docs\": 0", "\"stale_docs\": 7"), ReadinessReport.class);

        assertThat(gate.evaluate(report, ALIAS, TARGET, Instant.parse("2026-12-12T08:10:00Z")))
                .anyMatch(p -> p.contains("REBUILD") && p.contains("7"));
    }
}

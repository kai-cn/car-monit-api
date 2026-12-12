package com.ruoyi.base.service.v3.es.cutover;

import static org.assertj.core.api.Assertions.assertThat;

import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

/**
 * 回滚门禁。
 *
 * <p>回滚是"出事时才会用到"的路径，所以每一条拒绝理由都必须能在事故现场被读懂：
 * 原因没填、别名状态不明、旧索引过期。测试重点不是"成功路径能跑"，
 * 而是<b>该拒绝的时候一个请求都没发</b>。
 */
class RollbackTest {

    private final List<Map<String, Object>> swaps = new ArrayList<Map<String, Object>>();
    private final List<String> audits = new ArrayList<String>();

    private CutoverService service(Map<String, List<String>> aliasState, List<String> existing) {
        AliasInspector inspector = new AliasInspector() {
            @Override
            public List<String> indicesOf(String alias) {
                return aliasState.getOrDefault(alias, List.of());
            }

            @Override
            public boolean exists(String index) {
                return existing.contains(index);
            }
        };
        CutoverAudit audit = (event, alias, from, to, operator, reason) ->
                audits.add(event + ":" + alias + ":" + from + "->" + to + ":" + operator + ":" + reason);
        ActivationGate gate = new ActivationGate(Duration.ofMinutes(30));
        return new CutoverService(gate, swaps::add, inspector, audit);
    }

    private static Map<String, List<String>> state(String alias, String... indices) {
        Map<String, List<String>> map = new LinkedHashMap<String, List<String>>();
        map.put(alias, List.of(indices));
        return map;
    }

    @Test
    @DisplayName("正常回滚：一次 _aliases，remove 新索引 + add 旧索引，并留审计")
    void rollbackSwapsOnce() {
        CutoverService svc = service(state("traffic", "traffic_v2"), List.of("traffic_v1", "traffic_v2"));

        CutoverService.Result result = svc.rollback("traffic", "traffic_v1", "INC-2026-1212-01", "ops-zhang");

        assertThat(result.activated()).isTrue();
        assertThat(swaps).hasSize(1);
        assertThat(CutoverService.isAtomicSwap(swaps.get(0))).isTrue();
        assertThat(swaps.get(0).toString())
                .contains("remove={index=traffic_v2, alias=traffic}")
                .contains("add={index=traffic_v1, alias=traffic}");
        assertThat(audits).containsExactly("ROLLBACK:traffic:traffic_v2->traffic_v1:ops-zhang:INC-2026-1212-01");
    }

    @Test
    @DisplayName("原因没填：拒绝，不发请求（回滚必须能回答为什么）")
    void blankReasonIsRejected() {
        CutoverService svc = service(state("traffic", "traffic_v2"), List.of("traffic_v1"));

        CutoverService.Result result = svc.rollback("traffic", "traffic_v1", "  ", "ops");

        assertThat(result.activated()).isFalse();
        assertThat(result.problems()).anyMatch(p -> p.contains("回滚原因必填"));
        assertThat(swaps).isEmpty();
    }

    @Test
    @DisplayName("旧索引已过保留期：拒绝并提示走重建，而不是切到不存在的索引")
    void missingOldIndexIsRejected() {
        CutoverService svc = service(state("traffic", "traffic_v2"), List.of("traffic_v2"));

        CutoverService.Result result = svc.rollback("traffic", "traffic_v1", "INC-1", "ops");

        assertThat(result.activated()).isFalse();
        assertThat(result.problems()).anyMatch(p -> p.contains("已不存在") && p.contains("重建"));
        assertThat(swaps).isEmpty();
    }

    @Test
    @DisplayName("别名指向多个索引：拒绝，要求人工确认（此前被手工改过）")
    void multipleIndicesRejected() {
        CutoverService svc = service(state("traffic", "traffic_v1", "traffic_v2"),
                List.of("traffic_v1", "traffic_v2"));

        CutoverService.Result result = svc.rollback("traffic", "traffic_v1", "INC-1", "ops");

        assertThat(result.activated()).isFalse();
        assertThat(result.problems()).anyMatch(p -> p.contains("多个索引"));
        assertThat(swaps).isEmpty();
    }

    @Test
    @DisplayName("已经在旧索引上：幂等，不重复发请求")
    void alreadyRolledBackIsIdempotent() {
        CutoverService svc = service(state("traffic", "traffic_v1"), List.of("traffic_v1", "traffic_v2"));

        CutoverService.Result result = svc.rollback("traffic", "traffic_v1", "INC-1", "ops");

        assertThat(result.activated()).isFalse();
        assertThat(result.problems()).containsExactly("别名已指向目标索引，无需回滚");
        assertThat(swaps).isEmpty();
        assertThat(audits).isEmpty();
    }

    @Test
    @DisplayName("别名不存在：拒绝，不猜起点")
    void unknownAliasRejected() {
        CutoverService svc = service(Map.of(), List.of("traffic_v1"));

        CutoverService.Result result = svc.rollback("traffic", "traffic_v1", "INC-1", "ops");

        assertThat(result.activated()).isFalse();
        assertThat(result.problems()).anyMatch(p -> p.contains("未指向任何索引"));
        assertThat(swaps).isEmpty();
    }

    @Test
    @DisplayName("未配置探测能力：拒绝回滚（宁可不回，不可乱回）")
    void missingInspectorRejected() {
        CutoverService svc = new CutoverService(
                new ActivationGate(Duration.ofMinutes(30)), swaps::add);

        CutoverService.Result result = svc.rollback("traffic", "traffic_v1", "INC-1", "ops");

        assertThat(result.activated()).isFalse();
        assertThat(result.problems()).anyMatch(p -> p.contains("未配置别名探测能力"));
        assertThat(swaps).isEmpty();
    }

    @Test
    @DisplayName("activate 成功也留审计（切换与回滚同一本账）")
    void activateIsAudited() {
        ReadinessReport report = new ReadinessReport(true, "ops", "m1", "traffic", "traffic_v2",
                Instant.now(), new ReadinessReport.Counts(100, 100),
                new ReadinessReport.RebuildDomain(0), List.of("traffic_v1"));
        CutoverService svc = service(state("traffic", "traffic_v1"), List.of("traffic_v1", "traffic_v2"));

        CutoverService.Result result = svc.activate("traffic", "traffic_v2", report);

        assertThat(result.activated()).isTrue();
        assertThat(audits).anyMatch(a -> a.startsWith("ACTIVATE:traffic:traffic_v1->traffic_v2"));
    }
}

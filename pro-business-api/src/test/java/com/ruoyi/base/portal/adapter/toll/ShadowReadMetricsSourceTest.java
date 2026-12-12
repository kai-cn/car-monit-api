package com.ruoyi.base.portal.adapter.toll;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.ruoyi.base.portal.MetricsQuery;
import com.ruoyi.base.portal.MetricsSnapshot;
import com.ruoyi.base.portal.MetricsSource;
import com.ruoyi.base.portal.PortalErrorCode;
import com.ruoyi.base.portal.PortalException;
import com.ruoyi.base.portal.PortalMeta;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

/**
 * 双读 Adapter 的行为：谁赢、谁降级、差异怎么留痕。
 *
 * <p>六条断言对应六个会出事的地方：金额差 1 分、比率差 0.05%、Gold 挂了、两边都挂、
 * 开关关掉、旧链路挂了。每一条都对应一次真实故障的形态。
 */
class ShadowReadMetricsSourceTest {

    private static final MetricsQuery QUERY = new MetricsQuery(
            "2026-12-09T16:00:00Z", "2026-12-10T16:00:00Z", "DAY", null, null, null, null, null,
            null, null, null, null, null, null, null, null, null, null, null, null, null, null);

    private final List<ShadowComparison> audited = new ArrayList<ShadowComparison>();

    private MetricsSnapshot snapshot(String source, Map<String, Object> data,
                                     MetricsSnapshot.DegradeLevel level, String quality) {
        return new MetricsSnapshot(data, Instant.parse("2026-12-10T16:00:00Z"),
                Instant.parse("2026-12-10T16:00:00Z"), source, "DAILY", false, false,
                level, new PortalMeta.Quality(quality, 0, false, "v1.0.0"));
    }

    private static MetricsSource fixed(MetricsSnapshot snapshot) {
        return (metricId, query, scopes) -> snapshot;
    }

    private static MetricsSource failing() {
        return (metricId, query, scopes) -> {
            throw PortalException.unavailable("down");
        };
    }

    private ShadowReadMetricsSource shadow(MetricsSource gold, MetricsSource legacy, ShadowSettings settings) {
        return new ShadowReadMetricsSource(gold, legacy, settings, audited::add);
    }

    private static Map<String, Object> overview(long fee, long flow, double rate) {
        Map<String, Object> data = new LinkedHashMap<String, Object>();
        data.put("receivedFeeFen", fee);
        data.put("totalFlow", flow);
        data.put("equipmentOnlineRate", rate);
        return data;
    }

    @Test
    @DisplayName("两边一致：返回 Gold，审计记 MATCH，质量 OK")
    void matchReturnsGold() {
        MetricsSource gold = fixed(snapshot("GOLD_DWS", overview(500000L, 1200L, 0.987),
                MetricsSnapshot.DegradeLevel.L0, "OK"));
        MetricsSource legacy = fixed(snapshot("ONLINE_DB", overview(500000L, 1200L, 0.987),
                MetricsSnapshot.DegradeLevel.L2, "OK"));

        MetricsSnapshot result = shadow(gold, legacy, ShadowSettings.shadow())
                .fetch("highway.overview", QUERY, Set.of("*"));

        assertThat(result.source()).isEqualTo("GOLD_DWS");
        assertThat(result.quality().status()).isEqualTo("OK");
        assertThat(audited).isNotEmpty().allMatch(ShadowComparison::explained);
    }

    @Test
    @DisplayName("金额差 1 分：判 DIVERGED（容差 0），仍返回 Gold 但质量 WARN")
    void moneyDifferenceIsDivergence() {
        MetricsSource gold = fixed(snapshot("GOLD_DWS", overview(500001L, 1200L, 0.987),
                MetricsSnapshot.DegradeLevel.L0, "OK"));
        MetricsSource legacy = fixed(snapshot("ONLINE_DB", overview(500000L, 1200L, 0.987),
                MetricsSnapshot.DegradeLevel.L2, "OK"));

        MetricsSnapshot result = shadow(gold, legacy, ShadowSettings.shadow())
                .fetch("highway.overview", QUERY, Set.of("*"));

        assertThat(result.quality().status()).isEqualTo("WARN");
        assertThat(audited).anySatisfy(c -> {
            assertThat(c.field()).isEqualTo("receivedFeeFen");
            assertThat(c.verdict()).isEqualTo(ShadowComparison.Verdict.DIVERGED);
            assertThat(c.tolerance()).isZero();
            assertThat(c.diff()).isEqualTo(1.0);
        });
    }

    @Test
    @DisplayName("比率差 0.05%：在相对容差内，判 MATCH")
    void smallRateDriftIsTolerated() {
        MetricsSource gold = fixed(snapshot("GOLD_DWS", overview(500000L, 1200L, 0.9875),
                MetricsSnapshot.DegradeLevel.L0, "OK"));
        MetricsSource legacy = fixed(snapshot("ONLINE_DB", overview(500000L, 1200L, 0.9870),
                MetricsSnapshot.DegradeLevel.L2, "OK"));

        MetricsSnapshot result = shadow(gold, legacy, ShadowSettings.shadow())
                .fetch("highway.overview", QUERY, Set.of("*"));

        assertThat(result.quality().status()).isEqualTo("OK");
        assertThat(audited).allMatch(ShadowComparison::explained);
    }

    @Test
    @DisplayName("Gold 挂了：回旧链路，source=ONLINE_DB、降 L2、质量 DEGRADED，并留 MISSING_GOLD")
    void goldFailureFallsBackToLegacy() {
        MetricsSource legacy = fixed(snapshot("ONLINE_DB", overview(500000L, 1200L, 0.987),
                MetricsSnapshot.DegradeLevel.L2, "OK"));

        MetricsSnapshot result = shadow(failing(), legacy, ShadowSettings.shadow())
                .fetch("highway.overview", QUERY, Set.of("*"));

        assertThat(result.source()).isEqualTo("ONLINE_DB");
        assertThat(result.degradeLevel()).isEqualTo(MetricsSnapshot.DegradeLevel.L2);
        assertThat(result.quality().status()).isEqualTo("DEGRADED");
        assertThat(audited).anyMatch(c -> c.verdict() == ShadowComparison.Verdict.MISSING_GOLD);
    }

    @Test
    @DisplayName("两边都挂：503 DATA_UNAVAILABLE，不返回空数据")
    void bothDownIs503() {
        assertThatThrownBy(() -> shadow(failing(), failing(), ShadowSettings.shadow())
                .fetch("highway.overview", QUERY, Set.of("*")))
                .isInstanceOf(PortalException.class)
                .extracting(ex -> ((PortalException) ex).code())
                .isEqualTo(PortalErrorCode.DATA_UNAVAILABLE);
    }

    @Test
    @DisplayName("开关关闭：直接读旧链路（回滚手段不依赖发布）")
    void disabledReadsLegacy() {
        MetricsSource gold = fixed(snapshot("GOLD_DWS", overview(500000L, 1200L, 0.987),
                MetricsSnapshot.DegradeLevel.L0, "OK"));
        MetricsSource legacy = fixed(snapshot("ONLINE_DB", overview(1L, 1L, 0.1),
                MetricsSnapshot.DegradeLevel.L2, "OK"));

        MetricsSnapshot result = shadow(gold, legacy, ShadowSettings.disabled())
                .fetch("highway.overview", QUERY, Set.of("*"));

        assertThat(result.source()).isEqualTo("ONLINE_DB");
        assertThat(audited).isEmpty();
    }

    @Test
    @DisplayName("旧链路挂了：仍返回 Gold，审计记 MISSING_LEGACY（影子期不能静默失效）")
    void legacyFailureKeepsGold() {
        MetricsSource gold = fixed(snapshot("GOLD_DWS", overview(500000L, 1200L, 0.987),
                MetricsSnapshot.DegradeLevel.L0, "OK"));

        MetricsSnapshot result = shadow(gold, failing(), ShadowSettings.shadow())
                .fetch("highway.overview", QUERY, Set.of("*"));

        assertThat(result.source()).isEqualTo("GOLD_DWS");
        assertThat(audited).anyMatch(c -> c.verdict() == ShadowComparison.Verdict.MISSING_LEGACY);
    }

    @Test
    @DisplayName("字段单边缺失：记 MISSING_GOLD/MISSING_LEGACY，不当作 0 比")
    void singleSidedFieldIsNotComparedAsZero() {
        Map<String, Object> goldData = overview(500000L, 1200L, 0.987);
        Map<String, Object> legacyData = new LinkedHashMap<String, Object>(goldData);
        legacyData.remove("equipmentOnlineRate");

        MetricsSnapshot result = shadow(
                fixed(snapshot("GOLD_DWS", goldData, MetricsSnapshot.DegradeLevel.L0, "OK")),
                fixed(snapshot("ONLINE_DB", legacyData, MetricsSnapshot.DegradeLevel.L2, "OK")),
                ShadowSettings.shadow())
                .fetch("highway.overview", QUERY, Set.of("*"));

        assertThat(result.quality().status()).isEqualTo("WARN");
        assertThat(audited).anySatisfy(c -> {
            assertThat(c.field()).isEqualTo("equipmentOnlineRate");
            assertThat(c.verdict()).isEqualTo(ShadowComparison.Verdict.MISSING_LEGACY);
            assertThat(c.diff()).isNull();
        });
    }
}

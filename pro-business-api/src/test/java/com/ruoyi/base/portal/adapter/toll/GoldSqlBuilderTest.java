package com.ruoyi.base.portal.adapter.toll;

import static org.assertj.core.api.Assertions.assertThat;

import com.ruoyi.base.portal.MetricsQuery;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

/**
 * SQL 构建的边界行为。
 *
 * <p>重点不是"SQL 长什么样"，而是三件事：
 * <b>机构码不进 SQL 文本</b>、<b>省域与机构两条路不能混</b>、<b>空授权必须查不到数据</b>。
 */
class GoldSqlBuilderTest {

    private static MetricsQuery query(String start, String end) {
        return new MetricsQuery(start, end, "DAY", null, null, null, null, null, null,
                null, null, null, null, null, null, null, null, null, null, null, null, null);
    }

    private static final MetricsQuery DAY = query("2026-12-09T16:00:00Z", "2026-12-10T16:00:00Z");

    @Test
    @DisplayName("省域组：四张表四条查询，且都带 * 行过滤")
    void provinceGroupSplitsByTable() {
        List<GoldSqlBuilder.GoldQuery> queries = GoldSqlBuilder.build(
                TollGoldCatalog.require(TollGoldCatalog.GROUP_HIGHWAY_OVERVIEW), DAY, Set.of("*"));

        assertThat(queries).hasSize(4);
        assertThat(queries).allSatisfy(q -> {
            assertThat(q.sql()).contains("lh_gold.").contains("= ?");
            assertThat(q.sql()).doesNotContain("org_code IN");
        });
        assertThat(queries).anySatisfy(q -> assertThat(q.sql()).contains("business_date BETWEEN ? AND ?"));
        assertThat(queries).anySatisfy(q -> assertThat(q.sql()).contains("window_start >= ?"));
    }

    @Test
    @DisplayName("机构组：org_code IN (?,?) 且参数按字典序，机构码不进 SQL 文本")
    void orgGroupUsesParameters() {
        String evil = "ORG' OR 1=1 --";
        List<GoldSqlBuilder.GoldQuery> queries = GoldSqlBuilder.build(
                TollGoldCatalog.require(TollGoldCatalog.GROUP_TOLL_SUMMARY), DAY, Set.of("ORG-2", evil));

        assertThat(queries).hasSize(1);
        GoldSqlBuilder.GoldQuery q = queries.get(0);
        assertThat(q.sql()).contains("org_code IN (?, ?)");
        assertThat(q.sql()).doesNotContain("ORG'").doesNotContain("1=1");
        assertThat(q.params()).contains(evil);
        // 字典序：'（39）< -（45），所以注入串排在 ORG-2 前面；
        // 顺序固定是为了让 SQL 与参数一一对应、日志可复现
        assertThat(q.params().subList(q.params().size() - 2, q.params().size()))
                .containsExactly(evil, "ORG-2");
    }

    @Test
    @DisplayName("空授权：机构组直接 AND 1=0，不返回任何行")
    void emptyScopeYieldsNoRows() {
        List<GoldSqlBuilder.GoldQuery> queries = GoldSqlBuilder.build(
                TollGoldCatalog.require(TollGoldCatalog.GROUP_TOLL_SUMMARY), DAY, Set.of());
        assertThat(queries.get(0).sql()).contains("AND 1 = 0");
    }

    @Test
    @DisplayName("非全省授权：省域查询追加 1=0，不查省域行")
    void provinceFieldsBlockedWithoutProvinceScope() {
        List<GoldSqlBuilder.GoldQuery> queries = GoldSqlBuilder.build(
                TollGoldCatalog.require(TollGoldCatalog.GROUP_HIGHWAY_OVERVIEW), DAY, Set.of("ORG-3601"));
        assertThat(queries).allSatisfy(q -> assertThat(q.sql()).contains("AND 1 = 0"));
    }

    @Test
    @DisplayName("时间窗口反了也不抛异常（交换边界），避免把参数问题伪装成数据源故障")
    void reversedWindowIsNormalised() {
        List<GoldSqlBuilder.GoldQuery> queries = GoldSqlBuilder.build(
                TollGoldCatalog.require(TollGoldCatalog.GROUP_TOLL_SUMMARY),
                query("2026-12-10T16:00:00Z", "2026-12-09T16:00:00Z"), Set.of("ORG-1"));
        assertThat(queries).hasSize(1);
        assertThat(queries.get(0).params()).hasSize(3);
    }

    @Test
    @DisplayName("日期按 Asia/Shanghai 业务日切分：UTC 16:00 属于次日")
    void businessDateUsesShanghaiZone() {
        assertThat(GoldSqlBuilder.toBusinessDate(java.time.Instant.parse("2026-12-09T16:00:00Z")))
                .isEqualTo(java.time.LocalDate.of(2026, 12, 10));
    }

    @Test
    @DisplayName("缺省时间窗口回落到最近 24 小时，不产生空 WHERE")
    void missingWindowFallsBackToLastDay() {
        List<GoldSqlBuilder.GoldQuery> queries = GoldSqlBuilder.build(
                TollGoldCatalog.require(TollGoldCatalog.GROUP_TOLL_SUMMARY),
                query(null, null), Set.of("ORG-1"));
        assertThat(queries.get(0).params()).hasSize(3);
        assertThat(queries.get(0).sql()).contains("BETWEEN ? AND ?");
    }

    @Test
    @DisplayName("Map.of 参数形态：SQL 中不含任何单引号字面量")
    void noStringLiteralsInSql() {
        for (GoldSqlBuilder.GoldQuery q : GoldSqlBuilder.build(
                TollGoldCatalog.require(TollGoldCatalog.GROUP_HIGHWAY_OVERVIEW), DAY, Set.of("*"))) {
            assertThat(q.sql()).doesNotContain("'");
        }
    }
}

package com.ruoyi.base.portal.adapter.toll;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.ruoyi.base.portal.PortalErrorCode;
import com.ruoyi.base.portal.PortalException;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

/**
 * 目录与口径源的交叉校验。
 *
 * <p>这里验的不是"代码能跑"，而是<b>三份口径还对不对得上</b>：
 * {@code appendix/C} 的 metricId、{@code v1.0/03} 的 Gold 列、本包的 Java 目录。
 * 任何一份单独改动都会让另外两份变成"看起来对、实际错"。
 */
class TollGoldCatalogTest {

    private static final Path CSV = Path.of("..", "docs", "unified-platform", "appendix", "C-指标注册表.csv");
    private static final Path TABLES = Path.of("..", "car-monit-lakehouse", "src", "lakehouse", "gold", "tables.py");

    @Test
    @DisplayName("每个登记字段的 metricId 都存在于指标注册表")
    void everyMetricIdExistsInRegistry() throws IOException {
        String csv = Files.readString(CSV, StandardCharsets.UTF_8);
        for (TollMetricGroup group : TollGoldCatalog.groups().values()) {
            for (TollMetricField field : group.fields()) {
                assertThat(csv)
                        .as("metricId %s 必须在 appendix/C 里", field.metricId())
                        .contains(field.metricId());
            }
        }
    }

    @Test
    @DisplayName("每个登记字段的列都存在于 lakehouse Gold 表定义")
    void everyColumnExistsInGoldTables() throws IOException {
        String tables = Files.readString(TABLES, StandardCharsets.UTF_8);
        for (TollMetricGroup group : TollGoldCatalog.groups().values()) {
            for (TollMetricField field : group.fields()) {
                assertThat(tables)
                        .as("列 %s.%s 必须在 tables.py 里定义", field.table(), field.column())
                        .contains("\"" + field.column() + "\"");
            }
        }
    }

    @Test
    @DisplayName("省域字段必须带 * 行过滤列；非省域字段必须不带")
    void provinceFieldsAreMarked() {
        TollMetricGroup overview = TollGoldCatalog.require(TollGoldCatalog.GROUP_HIGHWAY_OVERVIEW);
        assertThat(overview.fields()).allMatch(TollMetricField::provinceOnly);

        TollMetricGroup toll = TollGoldCatalog.require(TollGoldCatalog.GROUP_TOLL_SUMMARY);
        assertThat(toll.fields()).noneMatch(TollMetricField::provinceOnly);
    }

    @Test
    @DisplayName("比率列只能是 AVG，金额列只能是 LONG")
    void aggregateAndTypeAreConsistent() {
        for (TollMetricGroup group : TollGoldCatalog.groups().values()) {
            for (TollMetricField field : group.fields()) {
                if (field.column().endsWith("_rate") || field.column().endsWith("_pct")) {
                    assertThat(field.aggregate())
                            .as("%s 是比率，跨日 SUM 会算出 >1", field.column())
                            .isEqualTo(TollMetricField.Aggregate.AVG);
                    assertThat(field.valueType()).isEqualTo(TollMetricField.ValueType.DOUBLE);
                }
                if (field.moneyInFen()) {
                    assertThat(field.valueType()).isEqualTo(TollMetricField.ValueType.LONG);
                }
            }
        }
    }

    @Test
    @DisplayName("未接入的组返回 503 而不是空数据")
    void unknownGroupIsUnavailable() {
        assertThatThrownBy(() -> TollGoldCatalog.require("traffic.flow"))
                .isInstanceOf(PortalException.class)
                .extracting(ex -> ((PortalException) ex).code())
                .isEqualTo(PortalErrorCode.DATA_UNAVAILABLE);
    }

    @Test
    @DisplayName("组清单与端点枚举的 metricGroup 命名风格一致（点号分隔、小写）")
    void groupNamesFollowEndpointConvention() {
        List<String> groups = List.copyOf(TollGoldCatalog.groups().keySet());
        assertThat(groups).allMatch(g -> g.matches("[a-z][a-z0-9_]*(\\.[a-z][a-z0-9_]*)+"));
        Map<String, TollMetricGroup> snapshot = TollGoldCatalog.groups();
        assertThat(snapshot).containsKeys(TollGoldCatalog.GROUP_HIGHWAY_OVERVIEW, TollGoldCatalog.GROUP_TOLL_SUMMARY);
    }
}

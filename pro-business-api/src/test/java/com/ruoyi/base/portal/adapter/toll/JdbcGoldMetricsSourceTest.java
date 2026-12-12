package com.ruoyi.base.portal.adapter.toll;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.ruoyi.base.portal.MetricsQuery;
import com.ruoyi.base.portal.MetricsSnapshot;
import com.ruoyi.base.portal.PortalErrorCode;
import com.ruoyi.base.portal.PortalException;
import java.math.BigDecimal;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.Statement;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

/**
 * Gold 取数的真实 SQL 执行（H2）。
 *
 * <p>用 H2 而不是 mock {@code Connection}：{@code SUM}/{@code AVG}/{@code BETWEEN}/{@code IN}
 * 这些最容易写错的地方，只有真跑一遍才知道对不对。mock 只能证明"我调了方法"。
 */
class JdbcGoldMetricsSourceTest {

    private static final String URL = "jdbc:h2:mem:gold_t16;DB_CLOSE_DELAY=-1";
    private static final Clock FIXED = Clock.fixed(Instant.parse("2026-12-11T02:00:00Z"), ZoneOffset.UTC);

    private JdbcGoldMetricsSource source;

    @BeforeEach
    void setUp() throws Exception {
        try (Connection conn = DriverManager.getConnection(URL, "sa", "");
             Statement st = conn.createStatement()) {
            st.execute("CREATE SCHEMA IF NOT EXISTS lh_gold");
            st.execute("DROP TABLE IF EXISTS lh_gold.dws_gantry_traffic_5m");
            st.execute("DROP TABLE IF EXISTS lh_gold.dws_toll_fee_1d");
            st.execute("DROP TABLE IF EXISTS lh_gold.dws_incident_1d");
            st.execute("DROP TABLE IF EXISTS lh_gold.dws_equipment_availability_1d");

            st.execute("CREATE TABLE lh_gold.dws_gantry_traffic_5m ("
                    + "gantry_id VARCHAR(32), travel_direction VARCHAR(16), window_start TIMESTAMP,"
                    + " total_flow_cnt BIGINT)");
            st.execute("CREATE TABLE lh_gold.dws_toll_fee_1d ("
                    + "station_id VARCHAR(32), org_code VARCHAR(32), business_date DATE,"
                    + " province_fee_fen BIGINT, fee_fen BIGINT, transaction_cnt BIGINT)");
            st.execute("CREATE TABLE lh_gold.dws_incident_1d ("
                    + "section_code VARCHAR(32), incident_type VARCHAR(32), business_date DATE,"
                    + " province_incident_cnt BIGINT)");
            st.execute("CREATE TABLE lh_gold.dws_equipment_availability_1d ("
                    + "org_code VARCHAR(32), device_type VARCHAR(32), business_date DATE,"
                    + " province_online_rate DOUBLE)");

            st.execute("INSERT INTO lh_gold.dws_gantry_traffic_5m VALUES "
                    + "('*','ALL',TIMESTAMP '2026-12-10 02:00:00',1200),"
                    + "('G-1','UP',TIMESTAMP '2026-12-10 02:00:00',700)");
            st.execute("INSERT INTO lh_gold.dws_toll_fee_1d VALUES "
                    + "('*','*',DATE '2026-12-10',500000,480000,120),"
                    + "('S-1','ORG-3601',DATE '2026-12-10',0,300000,80),"
                    + "('S-2','ORG-3602',DATE '2026-12-10',0,180000,40)");
            st.execute("INSERT INTO lh_gold.dws_incident_1d VALUES "
                    + "('*','ALL',DATE '2026-12-10',7),"
                    + "('SEC-1','ACCIDENT',DATE '2026-12-10',3)");
            st.execute("INSERT INTO lh_gold.dws_equipment_availability_1d VALUES "
                    + "('*','ALL',DATE '2026-12-10',0.987),"
                    + "('ORG-3601','CAMERA',DATE '2026-12-10',0.95)");
        }
        source = new JdbcGoldMetricsSource(() -> DriverManager.getConnection(URL, "sa", ""),
                FIXED, "v1.0.0");
    }

    private static MetricsQuery window(String start, String end) {
        return new MetricsQuery(start, end, "DAY", null, null, null, null, null, null,
                null, null, null, null, null, null, null, null, null, null, null, null, null);
    }

    private static final MetricsQuery DAY =
            window("2026-12-09T16:00:00Z", "2026-12-10T16:00:00Z");

    @Test
    @DisplayName("全省授权：四个字段都返回，金额保持分、比率不放大")
    void provinceOverview() {
        MetricsSnapshot snapshot = source.fetch("highway.overview", DAY, Set.of("*"));

        assertThat(snapshot.data()).containsEntry("totalFlow", 1200L)
                .containsEntry("receivedFeeFen", 500000L)
                .containsEntry("incidentCount", 7L)
                .containsEntry("equipmentOnlineRate", 0.987);
        assertThat(snapshot.source()).isEqualTo("GOLD_DWS");
        assertThat(snapshot.freshnessTier()).isEqualTo("DAILY");
        assertThat(snapshot.partial()).isFalse();
        assertThat(snapshot.degradeLevel()).isEqualTo(MetricsSnapshot.DegradeLevel.L0);
        assertThat(snapshot.quality().status()).isEqualTo("OK");
        assertThat(snapshot.asOf()).isEqualTo(Instant.parse("2026-12-10T16:00:00Z"));
    }

    @Test
    @DisplayName("非全省授权：省域字段缺席 + partial，绝不返回 0 冒充")
    void provinceFieldsHiddenWithoutProvinceScope() {
        MetricsSnapshot snapshot = source.fetch("highway.overview", DAY, Set.of("ORG-3601"));

        assertThat(snapshot.data()).doesNotContainKeys("totalFlow", "receivedFeeFen", "incidentCount");
        assertThat(snapshot.partial()).isTrue();
        assertThat(snapshot.quality().status()).isEqualTo("WARN");
    }

    @Test
    @DisplayName("机构组：按 org_code 过滤后求和，只含授权机构")
    void tollSummaryFiltersByOrg() {
        MetricsSnapshot snapshot = source.fetch("toll.summary", DAY, Set.of("ORG-3601"));

        assertThat(snapshot.data()).containsEntry("receivedFeeFen", 300000L)
                .containsEntry("transactionCount", 80L);
        assertThat(snapshot.partial()).isFalse();
    }

    @Test
    @DisplayName("空授权：查不到任何行，字段全缺席（不泄露全省数字）")
    void emptyScopeReturnsNothing() {
        MetricsSnapshot snapshot = source.fetch("toll.summary", DAY, Set.of());
        assertThat(snapshot.data()).isEmpty();
        assertThat(snapshot.partial()).isTrue();
    }

    @Test
    @DisplayName("窗口内无数据：字段缺席而不是 0")
    void noRowsMeansMissingNotZero() {
        MetricsSnapshot snapshot = source.fetch("toll.summary",
                window("2020-01-01T00:00:00Z", "2020-01-02T00:00:00Z"), Set.of("ORG-3601"));
        assertThat(snapshot.data()).doesNotContainKey("receivedFeeFen");
        assertThat(snapshot.partial()).isTrue();
    }

    @Test
    @DisplayName("超过承诺新鲜度：stale=true 且降 L1")
    void staleDataIsMarked() {
        MetricsSnapshot snapshot = source.fetch("toll.summary",
                window("2026-12-01T00:00:00Z", "2026-12-02T00:00:00Z"), Set.of("ORG-3601"));
        assertThat(snapshot.stale()).isTrue();
        assertThat(snapshot.degradeLevel()).isEqualTo(MetricsSnapshot.DegradeLevel.L1);
    }

    @Test
    @DisplayName("未接入组：503，不猜表名")
    void unknownGroupUnavailable() {
        assertThatThrownBy(() -> source.fetch("traffic.flow", DAY, Set.of("*")))
                .isInstanceOf(PortalException.class)
                .extracting(ex -> ((PortalException) ex).code())
                .isEqualTo(PortalErrorCode.DATA_UNAVAILABLE);
    }

    @Test
    @DisplayName("取值换算：LONG 四舍五入到整数，DOUBLE 保留小数")
    void conversion() {
        TollMetricField money = new TollMetricField("receivedFeeFen", "m", "t", "c",
                TollMetricField.Aggregate.SUM, null, "business_date", true,
                TollMetricField.ValueType.LONG, 1);
        assertThat(JdbcGoldMetricsSource.convert(money, new BigDecimal("1234.6"))).isEqualTo(1235L);

        TollMetricField rate = new TollMetricField("equipmentOnlineRate", "m", "t", "c",
                TollMetricField.Aggregate.AVG, null, "business_date", true,
                TollMetricField.ValueType.DOUBLE, 1);
        assertThat(JdbcGoldMetricsSource.convert(rate, new BigDecimal("0.9871"))).isEqualTo(0.9871);
    }

    @Test
    @DisplayName("参数绑定后查询可复现：同窗口同授权结果稳定")
    void deterministic() {
        MetricsSnapshot first = source.fetch("toll.summary", DAY, Set.of("ORG-3601", "ORG-3602"));
        MetricsSnapshot second = source.fetch("toll.summary", DAY, Set.of("ORG-3602", "ORG-3601"));
        assertThat(first.data()).isEqualTo(second.data());
        assertThat(first.data()).containsEntry("receivedFeeFen", 480000L);
        assertThat(first.data()).isInstanceOf(Map.class);
    }
}

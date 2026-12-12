package com.ruoyi.base.portal.adapter.toll;

import com.ruoyi.base.portal.MetricsQuery;
import com.ruoyi.base.portal.MetricsSnapshot;
import com.ruoyi.base.portal.MetricsSource;
import com.ruoyi.base.portal.PortalMeta;
import com.ruoyi.base.portal.PortalException;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Gold 取数实现（T-16 首个域：收费）。
 *
 * <p>关键取舍：
 * <ul>
 *   <li><b>省域字段对非全省授权不返回</b>：不是"返回 0"，也不是 403，而是<b>字段缺席 + partial=true</b>。
 *       返回 0 会让前端画成"全省今天没车"；403 会暴露"这里有省域数据"。</li>
 *   <li><b>NULL 不当 0</b>：窗口内没有数据时 SUM 返回 NULL。把 NULL 当 0 会把
 *       "这一天还没算" 变成 "这一天流量为零"，是月底对账最常吵的一类问题。</li>
 *   <li><b>比率不跨日 SUM</b>：{@link TollMetricField.Aggregate#AVG} 由目录固定，代码不做二次判断。</li>
 * </ul>
 */
public class JdbcGoldMetricsSource implements MetricsSource {

    private static final Logger log = LoggerFactory.getLogger(JdbcGoldMetricsSource.class);

    static final String SOURCE = "GOLD_DWS";

    private final ConnectionFactory connections;
    private final Clock clock;
    private final String metricVersion;

    public JdbcGoldMetricsSource(ConnectionFactory connections, Clock clock, String metricVersion) {
        this.connections = connections;
        this.clock = clock == null ? Clock.systemUTC() : clock;
        this.metricVersion = metricVersion == null ? "v1.0.0" : metricVersion;
    }

    @Override
    public MetricsSnapshot fetch(String metricId, MetricsQuery query, Set<String> orgScopes) {
        TollMetricGroup group = TollGoldCatalog.require(metricId);
        boolean provinceScope = orgScopes != null && orgScopes.contains("*");

        Map<String, Object> data = new LinkedHashMap<String, Object>();
        boolean partial = false;
        List<GoldSqlBuilder.GoldQuery> queries = GoldSqlBuilder.build(group, query, orgScopes);

        for (GoldSqlBuilder.GoldQuery planned : queries) {
            List<TollMetricField> fields = planned.fields();
            boolean allSkipped = fields.stream().allMatch(f -> f.provinceOnly() && !provinceScope);
            if (allSkipped) {
                partial = true;
                continue;
            }
            try (Connection conn = connections.open();
                 PreparedStatement ps = conn.prepareStatement(planned.sql())) {
                bind(ps, planned.params());
                try (ResultSet rs = ps.executeQuery()) {
                    if (!rs.next()) {
                        partial = true;
                        continue;
                    }
                    for (int i = 0; i < fields.size(); i++) {
                        TollMetricField field = fields.get(i);
                        if (field.provinceOnly() && !provinceScope) {
                            partial = true;
                            continue;
                        }
                        BigDecimal raw = rs.getBigDecimal(i + 1);
                        if (raw == null) {
                            // 窗口内无数据：字段缺席，而不是 0
                            partial = true;
                            continue;
                        }
                        data.put(field.responseField(), convert(field, raw));
                    }
                }
            } catch (SQLException ex) {
                log.warn("[Portal] Gold 查询失败 group={} sql={} cause={}", group.group(),
                        planned.sql(), ex.toString());
                throw new PortalException(com.ruoyi.base.portal.PortalErrorCode.DATA_UNAVAILABLE,
                        "Gold 指标查询失败：" + group.group(), Map.of("group", group.group()), ex);
            }
        }

        Instant end = GoldSqlBuilder.parseInstant(query.endTime(), clock.instant());
        boolean stale = isStale(clock, group.freshnessTier(), end);
        MetricsSnapshot.DegradeLevel level = stale
                ? MetricsSnapshot.DegradeLevel.L1
                : MetricsSnapshot.DegradeLevel.L0;
        PortalMeta.Quality quality = new PortalMeta.Quality(
                partial ? "WARN" : "OK", 0, false, metricVersion);

        return new MetricsSnapshot(data, end, end, SOURCE, group.freshnessTier(),
                partial, stale, level, quality);
    }

    private static void bind(PreparedStatement ps, List<Object> params) throws SQLException {
        for (int i = 0; i < params.size(); i++) {
            ps.setObject(i + 1, params.get(i));
        }
    }

    static Object convert(TollMetricField field, BigDecimal raw) {
        if (field.valueType() == TollMetricField.ValueType.LONG) {
            BigDecimal scaled = raw;
            if (field.divisor() != 1.0) {
                scaled = raw.divide(BigDecimal.valueOf(field.divisor()), 0, RoundingMode.HALF_UP);
            }
            return scaled.setScale(0, RoundingMode.HALF_UP).longValueExact();
        }
        double value = raw.doubleValue();
        return field.divisor() == 1.0 ? value : value / field.divisor();
    }

    /** 承诺新鲜度：日表 26h（T+1 06:00 前出数），小时表 2h，5 分钟表 15min。 */
    static boolean isStale(Clock clock, String freshnessTier, Instant dataCutoff) {
        Duration allowed = switch (freshnessTier == null ? "" : freshnessTier) {
            case "FIVE_MIN" -> Duration.ofMinutes(15);
            case "HOURLY" -> Duration.ofHours(2);
            case "DAILY" -> Duration.ofHours(26);
            default -> Duration.ofHours(26);
        };
        return dataCutoff.isBefore(clock.instant().minus(allowed));
    }
}

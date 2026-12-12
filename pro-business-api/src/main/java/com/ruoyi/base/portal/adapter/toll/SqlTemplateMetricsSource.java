package com.ruoyi.base.portal.adapter.toll;

import com.ruoyi.base.portal.MetricsQuery;
import com.ruoyi.base.portal.MetricsSnapshot;
import com.ruoyi.base.portal.MetricsSource;
import com.ruoyi.base.portal.PortalException;
import com.ruoyi.base.portal.PortalMeta;

import java.math.BigDecimal;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.ResultSetMetaData;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

/**
 * 旧链路读取（影子比对的对照组），SQL 由运维按组配置。
 *
 * <p>为什么不直接调 {@code BigScreenStatsService}：旧大屏服务返回的是
 * Escape/Audit/Income 三种视图对象，与 Portal 的指标组不是同一套语义，
 * 硬接会把"逃费统计"当成"收费汇总"。这里的定位是<b>可配置的对照查询</b>：
 * 运维把现网大屏实际执行的那条 SQL 贴进配置，双跑比的就是"现网数"。
 *
 * <p>约束：
 * <ul>
 *   <li>只允许单条 {@code SELECT}（防误配成写语句）；</li>
 *   <li>结果列名必须与响应字段同名，列名对不上就视为"旧链路没这个数"，进 MISSING_LEGACY；</li>
 *   <li>参数只有两个：窗口起点、窗口终点。</li>
 * </ul>
 */
public class SqlTemplateMetricsSource implements MetricsSource {

    private final ConnectionFactory connections;
    private final Map<String, String> sqlByGroup;
    private final Clock clock;
    private final String freshnessTier;

    public SqlTemplateMetricsSource(ConnectionFactory connections, Map<String, String> sqlByGroup,
                                    Clock clock, String freshnessTier) {
        this.connections = connections;
        this.sqlByGroup = Map.copyOf(sqlByGroup);
        this.clock = clock == null ? Clock.systemUTC() : clock;
        this.freshnessTier = freshnessTier == null ? "DAILY" : freshnessTier;
    }

    @Override
    public MetricsSnapshot fetch(String metricId, MetricsQuery query, Set<String> orgScopes) {
        String sql = sqlByGroup.get(metricId);
        if (sql == null || sql.isBlank()) {
            throw PortalException.unavailable("旧链路未配置指标组 " + metricId + " 的对照 SQL");
        }
        if (!sql.trim().regionMatches(true, 0, "select", 0, 6)) {
            throw PortalException.unavailable("旧链路对照 SQL 必须是 SELECT：" + metricId);
        }

        Instant end = GoldSqlBuilder.parseInstant(query.endTime(), clock.instant());
        Instant start = GoldSqlBuilder.parseInstant(query.startTime(), end.minusSeconds(86_400));

        Map<String, Object> data = new LinkedHashMap<String, Object>();
        try (Connection conn = connections.open();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setTimestamp(1, Timestamp.from(start));
            ps.setTimestamp(2, Timestamp.from(end));
            try (ResultSet rs = ps.executeQuery()) {
                if (rs.next()) {
                    ResultSetMetaData meta = rs.getMetaData();
                    for (int i = 1; i <= meta.getColumnCount(); i++) {
                        String label = meta.getColumnLabel(i);
                        BigDecimal value = rs.getBigDecimal(i);
                        if (label != null && value != null) {
                            data.put(label, value);
                        }
                    }
                }
            }
        } catch (SQLException ex) {
            throw PortalException.unavailable("旧链路查询失败：" + metricId);
        }

        return new MetricsSnapshot(data, end, end, "ONLINE_DB", freshnessTier,
                data.isEmpty(), false, MetricsSnapshot.DegradeLevel.L2,
                new PortalMeta.Quality("OK", 0, false, "legacy"));
    }
}

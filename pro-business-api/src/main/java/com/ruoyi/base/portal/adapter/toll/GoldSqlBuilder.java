package com.ruoyi.base.portal.adapter.toll;

import com.ruoyi.base.portal.MetricsQuery;

import java.sql.Date;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 把"指标组 + 查询"翻译成参数化 SQL。
 *
 * <p>三条不能破的约束：
 * <ol>
 *   <li><b>标识符零外部输入</b>：表名/列名/时间列全部来自 {@link TollGoldCatalog}；</li>
 *   <li><b>值全部走占位符</b>：机构码、时间边界都进 {@code ?}，拼接字符串一律不做；</li>
 *   <li><b>一次查询只打一张表</b>：不同表的时间列不同（{@code business_date} vs {@code window_start}），
 *       硬塞进一个 UNION 会让"日表按天、5 分钟表按时间戳"的边界条件互相污染。</li>
 * </ol>
 *
 * <p>省域字段与机构字段分两条 SQL：{@code *} 行是全省汇总，带 {@code org_code IN (...)} 会把它过滤掉，
 * 结果恒为空——这种"永远返回 0"的查询最难查，所以在构建阶段就按语义拆开。
 */
public final class GoldSqlBuilder {

    private static final ZoneId BUSINESS_ZONE = ZoneId.of("Asia/Shanghai");
    private static final String GOLD_SCHEMA = "lh_gold";
    private static final String PROVINCE_MARK = "*";

    private GoldSqlBuilder() {
    }

    /** 一条待执行查询：SQL、按位置绑定的参数，以及各别名对应的字段（顺序即 f0..fn）。 */
    public record GoldQuery(String sql, List<Object> params, List<TollMetricField> fields) {

        public GoldQuery {
            params = List.copyOf(params);
            fields = List.copyOf(fields);
        }
    }

    /**
     * @param group     指标组（标识符白名单）
     * @param query     已通过校验的查询
     * @param orgScopes 已求交的机构范围；{@code *} 表示全省
     * @return 每张表一条查询，顺序稳定（便于断言与日志复现）
     */
    public static List<GoldQuery> build(TollMetricGroup group, MetricsQuery query, Set<String> orgScopes) {
        Instant end = parseInstant(query.endTime(), Instant.now());
        Instant start = parseInstant(query.startTime(), end.minusSeconds(86_400));
        if (start.isAfter(end)) {
            Instant tmp = start;
            start = end;
            end = tmp;
        }
        boolean provinceScope = orgScopes != null && orgScopes.contains(PROVINCE_MARK);
        List<String> orgs = sortedScopes(orgScopes);

        Map<String, List<TollMetricField>> byTable = new LinkedHashMap<String, List<TollMetricField>>();
        for (TollMetricField field : group.fields()) {
            byTable.computeIfAbsent(field.table() + "|" + field.provinceOnly(), k -> new ArrayList<TollMetricField>())
                    .add(field);
        }

        List<GoldQuery> queries = new ArrayList<GoldQuery>();
        for (Map.Entry<String, List<TollMetricField>> entry : byTable.entrySet()) {
            List<TollMetricField> fields = entry.getValue();
            TollMetricField first = fields.get(0);

            StringBuilder sql = new StringBuilder("SELECT ");
            for (int i = 0; i < fields.size(); i++) {
                TollMetricField f = fields.get(i);
                if (i > 0) {
                    sql.append(", ");
                }
                // 聚合函数与列名都来自白名单，不含任何用户输入
                sql.append(f.aggregate()).append('(').append(f.column()).append(") AS f").append(i);
            }
            sql.append(" FROM ").append(GOLD_SCHEMA).append('.').append(first.table()).append(" WHERE ");

            List<Object> params = new ArrayList<Object>();
            if (first.daily()) {
                sql.append(first.timeColumn()).append(" BETWEEN ? AND ?");
                params.add(Date.valueOf(toBusinessDate(start)));
                params.add(Date.valueOf(toBusinessDate(end)));
            } else {
                sql.append(first.timeColumn()).append(" >= ? AND ").append(first.timeColumn()).append(" < ?");
                params.add(Timestamp.from(start));
                params.add(Timestamp.from(end));
            }

            if (first.provinceOnly()) {
                sql.append(" AND ").append(first.provinceFilterColumn()).append(" = ?");
                params.add(PROVINCE_MARK);
                if (!provinceScope) {
                    // 非全省授权却要省域汇总：不查库，直接返回空集（由上层标记 partial）。
                    // 写成 "AND 1 = 0" 而不是抛 403：403 会告诉调用方"这里有省域数据"，
                    // 而正确行为是"这组数对你不存在"。
                    sql.append(" AND 1 = 0");
                }
            } else if (orgs.isEmpty()) {
                sql.append(" AND 1 = 0");
            } else {
                sql.append(" AND org_code IN (");
                for (int i = 0; i < orgs.size(); i++) {
                    sql.append(i == 0 ? "?" : ", ?");
                    params.add(orgs.get(i));
                }
                sql.append(')');
            }

            queries.add(new GoldQuery(sql.toString(), params, fields));
        }
        return queries;
    }

    static Instant parseInstant(String raw, Instant fallback) {
        if (raw == null || raw.isBlank()) {
            return fallback;
        }
        try {
            return Instant.parse(raw.trim());
        } catch (RuntimeException ex) {
            // 校验器已经拦过格式；这里兜底成 fallback 而不是抛异常，
            // 避免"时间格式错"被伪装成"数据源不可用"。
            return fallback;
        }
    }

    static LocalDate toBusinessDate(Instant instant) {
        return LocalDate.ofInstant(instant, BUSINESS_ZONE);
    }

    private static List<String> sortedScopes(Set<String> orgScopes) {
        if (orgScopes == null || orgScopes.isEmpty()) {
            return List.of();
        }
        List<String> sorted = new ArrayList<String>(orgScopes);
        sorted.remove(PROVINCE_MARK);
        sorted.sort(String::compareTo);
        return sorted;
    }
}

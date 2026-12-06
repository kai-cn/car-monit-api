/*
 * @description 派生字段注册表：逻辑表 → 若干 Deriver（多列合成一个 ES 字段）。
 *
 *              为什么需要注册表：route_tolls 这类字段不是「源列直接投影」（TableSpec.fieldMap
 *              能表达的是一列对一个字段），而是「多列合成 + 去重 + 空值不写」。它必须被
 *              回灌（SearchDocumentMapper.toDocument）、CDC/Outbox（TrailOutboxPayload）、
 *              存量补齐（EsDeriveFieldCli）三条写入路径共用同一份规则；此前规则散落在
 *              mapper 的 if ("trail") 分支里，工具侧只能再硬编码一次 --table/--field 白名单，
 *              新增一个派生字段就要改三处（P3-4）。
 *
 *              注册表化后：新增派生字段只需实现一个 Deriver 并注册到对应逻辑表；
 *              工具侧通过 find(table, field) 取规则，不再维护第二份白名单。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.search;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 派生字段注册表（不可变、线程安全）。
 */
public final class DerivedFields {

    /** 一个派生字段的规则：字段名 + 从源行列推导值。 */
    public interface Deriver {
        /** 目标 ES 字段名。 */
        String field();

        /**
         * 从源行列推导字段值。
         *
         * @return null 表示「没有可写内容」，调用方**不写该字段**（不要写空数组/null：
         *         那会让「无数据」和「未派生」两种状态在文档里无法区分）
         */
        Object derive(Map<String, Object> row);
    }

    private static final Map<String, List<Deriver>> BY_LOGICAL;

    static {
        Map<String, List<Deriver>> m = new LinkedHashMap<String, List<Deriver>>();
        // 轨迹：出入口收费站名 → route_tolls。v2 模板把 entollstationname /
        // extollstationname 设为 index:false，按收费站查询只能依赖该派生数组。
        m.put("trail", Collections.<Deriver>singletonList(new TrailTollNames()));
        BY_LOGICAL = Collections.unmodifiableMap(m);
    }

    private DerivedFields() {
    }

    /** 对一行源数据应用该逻辑表的全部派生规则，结果写入 doc（null 值跳过）。 */
    public static void apply(String logicalName, Map<String, Object> row, Map<String, Object> doc) {
        for (Deriver deriver : derivers(logicalName)) {
            Object value = deriver.derive(row);
            if (value != null) {
                doc.put(deriver.field(), value);
            }
        }
    }

    /** 某逻辑表注册的全部派生规则；没有则返回空列表。 */
    public static List<Deriver> derivers(String logicalName) {
        List<Deriver> list = BY_LOGICAL.get(logicalName);
        return list == null ? Collections.<Deriver>emptyList() : list;
    }

    /** 按逻辑表 + 字段名找规则；不存在返回 null（工具侧用它替代硬编码白名单）。 */
    public static Deriver find(String logicalName, String field) {
        for (Deriver deriver : derivers(logicalName)) {
            if (deriver.field().equals(field)) {
                return deriver;
            }
        }
        return null;
    }

    /** 某逻辑表已注册的派生字段名（用于报错提示与文档生成）。 */
    public static List<String> fieldNames(String logicalName) {
        List<String> names = new ArrayList<String>();
        for (Deriver deriver : derivers(logicalName)) {
            names.add(deriver.field());
        }
        return names;
    }

    /**
     * 出入口收费站名 → {@code route_tolls} 派生数组（去重保序，最多 2 项）。
     * <p>为什么需要派生：{@code entollstationname/extollstationname} 在 v2 模板里是
     * {@code index:false + doc_values:false}——字段在 _source 里看得见，但 term/wildcard/exists
     * 都查不到（实测 exists 命中 0）。轨迹表只有这两列能表达「收费站」，所以按收费站过滤
     * 在 ES 侧曾经是假支持：查询被迫降级 MySQL like，导出直接不支持。
     * <p>返回 null 表示两列都为空：此时**不写空数组**，避免「无收费站信息」和
     * 「有收费站但没派生」两种状态在文档里混在一起。
     */
    public static List<String> tollNames(Map<String, Object> row) {
        if (row == null) {
            return null;
        }
        String entry = text(row.get("entollstationname"));
        String exit = text(row.get("extollstationname"));
        if (entry == null && exit == null) {
            return null;
        }
        List<String> names = new ArrayList<String>(2);
        if (entry != null) {
            names.add(entry);
        }
        if (exit != null && !names.contains(exit)) {
            names.add(exit);
        }
        return names;
    }

    /** 空串按「没有值」处理：模拟器会写 ""（见 EventFactory），当成收费站名会造出空 term。 */
    private static String text(Object value) {
        if (value == null) {
            return null;
        }
        String s = String.valueOf(value).trim();
        return s.isEmpty() ? null : s;
    }

    /** trail.route_tolls 的规则实现。 */
    private static final class TrailTollNames implements Deriver {
        @Override
        public String field() {
            return "route_tolls";
        }

        @Override
        public Object derive(Map<String, Object> row) {
            return tollNames(row);
        }
    }
}

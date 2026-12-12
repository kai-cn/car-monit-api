package com.ruoyi.base.portal.adapter.toll;

/**
 * 一个 Gold 指标字段：响应字段名 → Gold 表列 → 聚合方式。
 *
 * <p>为什么把"表名/列名"写进目录而不是拼在 SQL 里：标识符是唯一无法参数化的部分。
 * 只要标识符来自外部输入，SQL 注入就没有防线；所以这里的每个取值都来自
 * {@link TollGoldCatalog} 的白名单，外部输入只以 {@code ?} 占位符进入。
 *
 * @param responseField 响应里的字段名（与 {@code appendix/F} 的 schema 逐字一致）
 * @param metricId      指标注册表 metricId（{@code appendix/C}），用于双跑与追溯
 * @param table         Gold 表名（不含 schema）
 * @param column        列名
 * @param aggregate     聚合方式；比率列只能 {@link Aggregate#AVG}，跨日 SUM 会算出 &gt;1 的在线率
 * @param provinceFilterColumn 全省口径行标记列（如 {@code gantry_id}），非全省字段传 {@code null}
 * @param timeColumn    时间列：日表 {@code business_date}，5 分钟/1 小时表 {@code window_start}
 * @param daily         是否按业务日过滤（{@code business_date} 是 DATE，按天比较）
 * @param valueType     取值类型（整数分/辆 vs 比率）
 * @param divisor       展示换算除数（1 表示不换算）；金额保持"分"入库，换算只在展示层
 */
public record TollMetricField(
        String responseField,
        String metricId,
        String table,
        String column,
        Aggregate aggregate,
        String provinceFilterColumn,
        String timeColumn,
        boolean daily,
        ValueType valueType,
        double divisor) {

    public enum Aggregate {
        SUM,
        AVG
    }

    public enum ValueType {
        LONG,
        DOUBLE
    }

    /** 全省口径字段：只有 {@code *} 行才有这个值，且只有全省授权才允许返回。 */
    public boolean provinceOnly() {
        return provinceFilterColumn != null;
    }

    /** 金额字段（单位分）：双跑容差必须为 0，不允许"差几分钱算匹配"。 */
    public boolean moneyInFen() {
        return responseField.endsWith("Fen");
    }
}

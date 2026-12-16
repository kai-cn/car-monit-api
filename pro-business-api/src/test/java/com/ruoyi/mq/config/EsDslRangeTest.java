package com.ruoyi.mq.config;

import co.elastic.clients.elasticsearch._types.query_dsl.Query;
import co.elastic.clients.json.JsonpUtils;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * ES 9.x range DSL 单测：EsDsl.range 输出 gte/lte/gt/lt（ES 7/8/9 通用），
 * 不再使用 HLRC 7.17 的 from/to/include_* 旧语法（ES 9 拒绝）。
 */
class EsDslRangeTest {

    @Test
    void emitsGteLteInsteadOfLegacyFromTo() {
        Query q = EsDsl.range("snapshottime")
                .format("yyyy-MM-dd HH:mm:ss")
                .gte("2026-11-10 00:00:00")
                .lte("2026-12-11 00:00:00")
                .query();
        String dsl = JsonpUtils.toString(q);
        assertThat(dsl).contains("\"gte\"").contains("2026-11-10 00:00:00");
        assertThat(dsl).contains("\"lte\"").contains("2026-12-11 00:00:00");
        assertThat(dsl).contains("\"format\"");
        assertThat(dsl).doesNotContain("\"from\"");
        assertThat(dsl).doesNotContain("\"to\"");
        assertThat(dsl).doesNotContain("include_lower");
        assertThat(dsl).doesNotContain("include_upper");
        assertThat(dsl).contains("\"range\"");
    }

    @Test
    void gtLtBoundaryUsesExclusiveOperators() {
        Query q = EsDsl.range("fee").gt(10).lt(99).query();
        String dsl = JsonpUtils.toString(q);
        assertThat(dsl).contains("\"gt\"").contains("10");
        assertThat(dsl).contains("\"lt\"").contains("99");
        assertThat(dsl).doesNotContain("\"gte\"").doesNotContain("\"lte\"");
    }

    @Test
    void composesInsideBoolFilterLikeRealQuery() {
        Query bool = EsDsl.bool()
                .filter(EsDsl.range("snapshottime")
                        .gte("2026-11-10 00:00:00").lte("2026-12-11 00:00:00").query())
                .must(EsDsl.wildcard("platenumber.keyword", "*FV948D*"))
                .build();
        String dsl = JsonpUtils.toString(bool);
        assertThat(dsl).contains("\"filter\"");
        assertThat(dsl).contains("\"gte\"").contains("\"lte\"");
        assertThat(dsl).doesNotContain("\"from\"").doesNotContain("include_lower");
    }
}

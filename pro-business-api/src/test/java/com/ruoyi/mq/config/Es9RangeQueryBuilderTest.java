package com.ruoyi.mq.config;

import org.elasticsearch.index.query.BoolQueryBuilder;
import org.elasticsearch.index.query.QueryBuilders;
import org.elasticsearch.search.builder.SearchSourceBuilder;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * ES9 range DSL 兼容性单测：验证 Es9RangeQueryBuilder 输出 gte/lte（ES7/8/9 通用），
 * 而不再使用 HLRC 7.17 固化的 from/to/include_*（ES9 拒绝）。
 * 注意 SearchSourceBuilder.toString() 输出的是 pretty 格式（键值之间有空格），断言按此匹配。
 */
class Es9RangeQueryBuilderTest {

    @Test
    void emitsGteLteInsteadOfLegacyFromTo() {
        String dsl = Es9RangeQueryBuilder.range("snapshottime")
                .format("yyyy-MM-dd HH:mm:ss")
                .gte("2026-11-10 00:00:00")
                .lte("2026-12-11 00:00:00")
                .toString();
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
        String dsl = Es9RangeQueryBuilder.range("fee").gt(10).lt(99).toString();
        assertThat(dsl).contains("\"gt\"").contains("10");
        assertThat(dsl).contains("\"lt\"").contains("99");
        assertThat(dsl).doesNotContain("\"gte\"").doesNotContain("\"lte\"");
    }

    @Test
    void composesInsideBoolFilterLikeRealQuery() {
        BoolQueryBuilder bool = QueryBuilders.boolQuery();
        bool.filter(Es9RangeQueryBuilder.range("snapshottime")
                .gte("2026-11-10 00:00:00").lte("2026-12-11 00:00:00"));
        bool.must(QueryBuilders.wildcardQuery("platenumber.keyword", "*FV948D*"));
        String dsl = new SearchSourceBuilder().query(bool).toString();
        assertThat(dsl).contains("\"filter\"");
        assertThat(dsl).contains("\"gte\"").contains("\"lte\"");
        assertThat(dsl).doesNotContain("\"from\"").doesNotContain("include_lower");
    }
}

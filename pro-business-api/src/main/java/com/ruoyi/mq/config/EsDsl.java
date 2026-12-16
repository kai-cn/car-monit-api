package com.ruoyi.mq.config;

import co.elastic.clients.elasticsearch._types.FieldValue;
import co.elastic.clients.elasticsearch._types.SortOptions;
import co.elastic.clients.elasticsearch._types.SortOrder;
import co.elastic.clients.elasticsearch._types.query_dsl.BoolQuery;
import co.elastic.clients.elasticsearch._types.query_dsl.Query;
import co.elastic.clients.elasticsearch._types.query_dsl.UntypedRangeQuery;
import co.elastic.clients.json.JsonData;

import java.util.Collection;
import java.util.List;
import java.util.function.Consumer;

/**
 * ES 9.x 查询 DSL 小工具：把常用查询构造收敛到一处，避免每个服务重复写 builder lambda。
 * 所有方法返回官方 Java API Client 的 {@link Query}。
 */
public final class EsDsl {

    private EsDsl() {
    }

    public static Bool bool() {
        return new Bool();
    }

    public static Query term(String field, String value) {
        return Query.of(q -> q.term(t -> t.field(field).value(value)));
    }

    public static Query term(String field, long value) {
        return Query.of(q -> q.term(t -> t.field(field).value(value)));
    }

    public static Query terms(String field, Collection<String> values) {
        List<FieldValue> fieldValues = values.stream().map(FieldValue::of).toList();
        return Query.of(q -> q.terms(t -> t.field(field).terms(tf -> tf.value(fieldValues))));
    }

    public static Query match(String field, String value) {
        return Query.of(q -> q.match(m -> m.field(field).query(value)));
    }

    public static Query matchFuzzy(String field, String value, String fuzziness) {
        return Query.of(q -> q.match(m -> m.field(field).query(value).fuzziness(fuzziness)));
    }

    public static Query matchPhrase(String field, String value) {
        return Query.of(q -> q.matchPhrase(m -> m.field(field).query(value)));
    }

    public static Query wildcard(String field, String pattern) {
        return Query.of(q -> q.wildcard(w -> w.field(field).value(pattern)));
    }

    /** range 查询：默认输出 gte/lte/gt/lt（ES 7/8/9 通用），不再使用 from/to 旧语法。 */
    public static Range range(String field) {
        return new Range(field);
    }

    public static SortOptions sortField(String field, boolean desc) {
        return sortField(field, desc, null);
    }

    public static SortOptions sortField(String field, boolean desc, String missing) {
        return SortOptions.of(s -> s.field(f -> {
            f.field(field).order(desc ? SortOrder.Desc : SortOrder.Asc);
            if (missing != null) {
                f.missing(missing);
            }
            return f;
        }));
    }

    /** bool 查询构造器（链式）。 */
    public static final class Bool {
        private final BoolQuery.Builder builder = new BoolQuery.Builder();

        public Bool filter(Query q) {
            builder.filter(q);
            return this;
        }

        public Bool must(Query q) {
            builder.must(q);
            return this;
        }

        public Bool should(Query q) {
            builder.should(q);
            return this;
        }

        public Bool mustNot(Query q) {
            builder.mustNot(q);
            return this;
        }

        public Bool minimumShouldMatch(int n) {
            builder.minimumShouldMatch(String.valueOf(n));
            return this;
        }

        public Query build() {
            BoolQuery b = builder.build();
            return Query.of(q -> q.bool(b));
        }
    }

    /** range 查询链式构造器；调用 {@link #query()} 得到 Query。 */
    public static final class Range {
        private final UntypedRangeQuery.Builder builder = new UntypedRangeQuery.Builder();

        private Range(String field) {
            builder.field(field);
        }

        public Range format(String format) {
            builder.format(format);
            return this;
        }

        public Range timeZone(String timeZone) {
            builder.timeZone(timeZone);
            return this;
        }

        public Range gte(Object value) {
            builder.gte(JsonData.of(value));
            return this;
        }

        public Range gt(Object value) {
            builder.gt(JsonData.of(value));
            return this;
        }

        public Range lte(Object value) {
            builder.lte(JsonData.of(value));
            return this;
        }

        public Range lt(Object value) {
            builder.lt(JsonData.of(value));
            return this;
        }

        public Query query() {
            UntypedRangeQuery r = builder.build();
            return Query.of(q -> q.range(rq -> rq.untyped(r)));
        }
    }

    /** 便捷方法：直接消费一个 Bool 构造器。 */
    public static Query bool(Consumer<Bool> consumer) {
        Bool b = new Bool();
        consumer.accept(b);
        return b.build();
    }
}

package com.ruoyi.mq.config;

import org.elasticsearch.common.io.stream.StreamOutput;
import org.elasticsearch.index.query.RangeQueryBuilder;
import org.elasticsearch.xcontent.XContentBuilder;
import org.elasticsearch.xcontent.ToXContent;

import java.io.IOException;

/**
 * ES 9.x 兼容的 range 查询构造器。
 *
 * <p>HLRC 7.17 的 {@link RangeQueryBuilder#doXContent} 固定把区间序列化为
 * {@code {"from":...,"to":...,"include_lower":true,"include_upper":true}}，
 * 这是 ES 7.x 的 wire 格式；ES 8.0 起废弃、9.0 起移除，ES9 报
 * {@code [range] query does not support [from]}（API 侧表现为
 * {@code [bool] failed to parse field [filter]}）。</p>
 *
 * <p>本类继承 {@code RangeQueryBuilder} 以完整保留 gte/lte/gt/lt/from/to/format/timeZone
 * 等公开 API，仅重写 {@code doXContent} 使用 ES 7/8/9 通用的 gte/lte 语法输出。
 * 因此旧集群（ES7/8）行为不变，新集群（ES9）可用；调用方只需把
 * {@code QueryBuilders.rangeQuery(x)} 换成 {@code Es9RangeQueryBuilder.range(x)}。</p>
 */
public class Es9RangeQueryBuilder extends RangeQueryBuilder {

    public static final String NAME = "range";

    public Es9RangeQueryBuilder(String fieldName) {
        super(fieldName);
    }

    /** 与 QueryBuilders.rangeQuery 同签名的工厂方法，便于替换。 */
    public static Es9RangeQueryBuilder range(String fieldName) {
        return new Es9RangeQueryBuilder(fieldName);
    }

    @Override
    protected void doXContent(XContentBuilder builder, ToXContent.Params params) throws IOException {
        // 父类 AbstractQueryBuilder 依赖 doXContent 写出完整的 {"range":{...}} 包裹，
        // 这里必须显式写出 range 这一层，否则 ES 报 unknown query [field]。
        builder.startObject(NAME);
        builder.startObject(fieldName());
        if (from() != null) {
            builder.field(includeLower() ? "gte" : "gt", from());
        }
        if (to() != null) {
            builder.field(includeUpper() ? "lte" : "lt", to());
        }
        if (format() != null) {
            builder.field("format", format());
        }
        if (timeZone() != null) {
            builder.field("time_zone", timeZone());
        }
        printBoostAndQueryName(builder);
        builder.endObject();
        builder.endObject();
    }

    @Override
    protected void doWriteTo(StreamOutput out) throws IOException {
        // 客户端侧不会用到 transport 序列化（HLRC 只走 REST）；保留父类行为即可。
        super.doWriteTo(out);
    }
}

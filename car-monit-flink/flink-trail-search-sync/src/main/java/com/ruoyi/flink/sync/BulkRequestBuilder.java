/*
 * @description bulk NDJSON 片段构造。抽成纯函数是为了能单测「版本语义」这一最容易写错的契约：
 *              _id 必须带逻辑表命名空间、version 必须等于 sourceSeq、version_type 必须是 external_gte。
 *              见 docs/flink/10 §5.3/§7.3。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.sync;

import com.ruoyi.flink.common.search.TableSpec;

/**
 * bulk 请求行构造器（无状态）。
 */
final class BulkRequestBuilder {

    private BulkRequestBuilder() {
    }

    /** `_id` = `逻辑表:主键`；5 张抓拍表的 big_id 会落在同一数值区间，不带前缀会互相覆盖。 */
    static String docId(TableSpec spec, String primaryKey) {
        return spec.logicalName() + ":" + primaryKey;
    }

    static String indexAction(String index, String id, long version) {
        return "{\"index\":{\"_index\":\"" + index + "\",\"_id\":\"" + escape(id)
                + "\",\"version\":" + version + ",\"version_type\":\"external_gte\"}}\n";
    }

    static String deleteAction(String index, String id, long version) {
        return "{\"delete\":{\"_index\":\"" + index + "\",\"_id\":\"" + escape(id)
                + "\",\"version\":" + version + ",\"version_type\":\"external_gte\"}}\n";
    }

    /** JSON 字符串转义：主键来自 DB，理论上安全，但 `_id` 里出现引号会让整个 bulk 报废。 */
    static String escape(String text) {
        return text.replace("\\", "\\\\").replace("\"", "\\\"");
    }
}

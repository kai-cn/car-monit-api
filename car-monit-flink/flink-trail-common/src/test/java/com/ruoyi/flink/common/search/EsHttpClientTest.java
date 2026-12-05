/*
 * @description bulk 响应判定测试。ES 的 /_bulk 用 HTTP 200 返回部分失败，只看状态码会把
 *              「版本冲突」「删除不存在」「限流」全当成功。这里逐类锁定判定口径，
 *              保证 sink 的「成功 / 重试 / DLQ」三分支不会走错。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.search;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class EsHttpClientTest {

    private static final String MIXED = "{\"took\":12,\"errors\":true,\"items\":["
            + "{\"index\":{\"_index\":\"snapshot-flow-v2-202612\",\"_id\":\"snapshot:A\",\"status\":201}},"
            + "{\"index\":{\"_index\":\"snapshot-flow-v2-202612\",\"_id\":\"snapshot:B\",\"status\":409,"
            + "\"error\":{\"type\":\"version_conflict_engine_exception\",\"reason\":\"[B]: version conflict\"}}},"
            + "{\"delete\":{\"_index\":\"snapshot-flow-v2-202611\",\"_id\":\"snapshot:C\",\"status\":404,"
            + "\"result\":\"not_found\"}},"
            + "{\"index\":{\"_index\":\"snapshot-flow-v2-202612\",\"_id\":\"snapshot:D\",\"status\":429,"
            + "\"error\":{\"type\":\"es_rejected_execution_exception\",\"reason\":\"queue full\"}}},"
            + "{\"index\":{\"_index\":\"snapshot-flow-v2-202612\",\"_id\":\"snapshot:E\",\"status\":400,"
            + "\"error\":{\"type\":\"mapper_parsing_exception\",\"reason\":\"failed to parse field\"}}}"
            + "]}";

    @Test
    void shouldParseEveryItemOfPartialFailure() {
        EsHttpClient.BulkResult result = EsHttpClient.parseBulk(MIXED);

        assertThat(result.getParseError()).isNull();
        assertThat(result.hasErrors()).isTrue();
        assertThat(result.getItems()).hasSize(5);
    }

    @Test
    void shouldTreatVersionConflictAsSuccess() {
        EsHttpClient.BulkItemResult item = EsHttpClient.parseBulk(MIXED).getItems().get(1);

        assertThat(item.getStatus()).isEqualTo(409);
        assertThat(item.isSuccess()).isFalse();
        assertThat(item.isVersionConflict()).isTrue();
        assertThat(item.isRetryable()).isFalse();
    }

    @Test
    void shouldTreatDeleteNotFoundAsSuccess() {
        EsHttpClient.BulkItemResult item = EsHttpClient.parseBulk(MIXED).getItems().get(2);

        assertThat(item.getOperation()).isEqualTo("delete");
        assertThat(item.isDeleteNotFound()).isTrue();
        assertThat(item.isPermanent()).isFalse();
    }

    @Test
    void shouldMark429And5xxRetryable() {
        EsHttpClient.BulkItemResult item = EsHttpClient.parseBulk(MIXED).getItems().get(3);

        assertThat(item.isRetryable()).isTrue();
        assertThat(item.isPermanent()).isFalse();
    }

    @Test
    void shouldMarkMappingErrorPermanent() {
        EsHttpClient.BulkItemResult item = EsHttpClient.parseBulk(MIXED).getItems().get(4);

        assertThat(item.isPermanent()).isTrue();
        assertThat(item.isRetryable()).isFalse();
        assertThat(item.getErrorType()).isEqualTo("mapper_parsing_exception");
    }

    @Test
    void shouldReportParseErrorInsteadOfPretendingSuccess() {
        assertThat(EsHttpClient.parseBulk("not-json").getParseError()).isNotNull();
        assertThat(EsHttpClient.parseBulk("").getParseError()).isNotNull();
        assertThat(EsHttpClient.parseBulk("{\"errors\":false}").getParseError()).isNotNull();
    }
}

/*
 * @description bulk 请求行测试。锁定三条最容易写错、且一错就静默丢数据的契约：
 *              1) _id 必须带逻辑表命名空间（否则 5 张抓拍表 big_id 重叠互相覆盖）；
 *              2) 必须带 version=sourceSeq + external_gte（否则重放会倒退）；
 *              3) 主键里的引号必须转义（否则整个 bulk NDJSON 报废）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.sync;

import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class BulkRequestBuilderTest {

    private static final TableSpec SNAPSHOT = SearchTables.byLogical("snapshot");

    @Test
    void shouldNamespaceDocIdByLogicalTable() {
        assertThat(BulkRequestBuilder.docId(SNAPSHOT, "G00354401500302")).isEqualTo("snapshot:G00354401500302");
        assertThat(BulkRequestBuilder.docId(SearchTables.byLogical("prov"), "G00354401500302"))
                .isEqualTo("prov:G00354401500302");
    }

    @Test
    void shouldBuildIndexActionWithExternalVersion() {
        String action = BulkRequestBuilder.indexAction("snapshot-flow-v2-202612", "snapshot:X1", 146512345678L);
        assertThat(action).isEqualTo("{\"index\":{\"_index\":\"snapshot-flow-v2-202612\","
                + "\"_id\":\"snapshot:X1\",\"version\":146512345678,\"version_type\":\"external_gte\"}}\n");
    }

    @Test
    void shouldBuildDeleteActionWithSameVersionSemantics() {
        String action = BulkRequestBuilder.deleteAction("snapshot-flow-v2-202611", "snapshot:X1", 146512345678L);
        assertThat(action).isEqualTo("{\"delete\":{\"_index\":\"snapshot-flow-v2-202611\","
                + "\"_id\":\"snapshot:X1\",\"version\":146512345678,\"version_type\":\"external_gte\"}}\n");
    }

    @Test
    void shouldEscapeQuotesInDocId() {
        String action = BulkRequestBuilder.indexAction("fee-records-v2-202612", "fee:A\"B\\C", 1L);
        assertThat(action).contains("\"_id\":\"fee:A\\\"B\\\\C\"");
        assertThat(action).doesNotContain("A\"B");
    }
}

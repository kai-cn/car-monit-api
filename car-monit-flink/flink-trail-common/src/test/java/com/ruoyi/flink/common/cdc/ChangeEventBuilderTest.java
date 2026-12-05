/*
 * @description 事件构造测试。这里锁定 v2 契约里两个曾把整条链路打空的坑：
 *              1) schemaVersion 必须是 2（消费端按 2 校验，默认 1 会被整批丢进 DLQ）；
 *              2) 业务时间必须从原始行的时间列取，投影后的文档里没有 business_time 字段
 *                 （ES 模板 dynamic=strict，多写这个字段会被 400 拒绝）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.cdc;

import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;
import org.junit.jupiter.api.Test;

import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.LinkedHashMap;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

class ChangeEventBuilderTest {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    private static final TableSpec SNAPSHOT = SearchTables.byLogical("snapshot");

    @Test
    void shouldBuildV2EventWithBusinessTime() {
        LocalDateTime time = LocalDateTime.of(2026, 12, 5, 10, 23, 0);
        long expected = time.atZone(ZONE).toInstant().toEpochMilli();
        Map<String, Object> row = row("G003544015003020261205102300001", time);

        ChangeEvent event = ChangeEventBuilder.build(SNAPSHOT, row, "INSERT",
                146512345678L, 1796456581456L, "cdc", "cdc:snapshot:146512345678:1");

        assertThat(event).isNotNull();
        assertThat(event.getSchemaVersion()).isEqualTo(2);
        assertThat(event.getTable()).isEqualTo("snapshot");
        assertThat(event.getPrimaryKey()).isEqualTo("G003544015003020261205102300001");
        assertThat(event.getEventTimeMillis()).isEqualTo(expected);
        assertThat(event.getSourceSeq()).isEqualTo(146512345678L);
        assertThat(event.getPayload()).containsEntry("snapshottime", expected);
        assertThat(event.getPayload()).doesNotContainKey("business_time");
    }

    @Test
    void shouldNotLeakDerivedDeleteFlagIntoWireContract() {
        ChangeEvent event = ChangeEventBuilder.build(SNAPSHOT, row("G1", LocalDateTime.of(2026, 12, 5, 10, 23, 0)),
                "INSERT", 1L, 2L, "cdc", "e3");

        assertThat(Json.write(event)).doesNotContain("\"delete\"");
    }

    @Test
    void shouldReturnNullWhenBusinessTimeMissing() {
        Map<String, Object> row = new LinkedHashMap<String, Object>();
        row.put("big_id", "G1");
        row.put("platenumber", "粤B12345");

        assertThat(ChangeEventBuilder.build(SNAPSHOT, row, "INSERT", 1L, 1L, "cdc", "e1")).isNull();
    }

    @Test
    void shouldReturnNullWhenPrimaryKeyMissing() {
        Map<String, Object> row = new LinkedHashMap<String, Object>();
        row.put("snapshottime", LocalDateTime.of(2026, 12, 5, 10, 23, 0));

        assertThat(ChangeEventBuilder.build(SNAPSHOT, row, "INSERT", 1L, 1L, "cdc", "e1")).isNull();
    }

    @Test
    void shouldNotCarryPayloadForDelete() {
        Map<String, Object> row = row("G1", LocalDateTime.of(2026, 12, 5, 10, 23, 0));

        ChangeEvent event = ChangeEventBuilder.build(SNAPSHOT, row, "DELETE", 9L, 10L, "cdc", "e2");

        assertThat(event).isNotNull();
        assertThat(event.isDelete()).isTrue();
        assertThat(event.getPayload()).isNull();
    }

    @Test
    void shouldExposeBusinessTimeOfRawRow() {
        LocalDateTime time = LocalDateTime.of(2026, 12, 5, 10, 23, 0);
        Map<String, Object> row = row("G1", time);

        assertThat(SearchDocumentMapper.businessTimeOf(SNAPSHOT, row))
                .isEqualTo(time.atZone(ZONE).toInstant().toEpochMilli());
        assertThat(SearchDocumentMapper.businessTimeOf(SNAPSHOT, new LinkedHashMap<String, Object>())).isNull();
    }

    @Test
    void shouldInterpretJdbcTimestampInBusinessZoneUnderUtcJvm() {
        java.util.TimeZone original = java.util.TimeZone.getDefault();
        try {
            // 容器/CI 默认 UTC；若实现用 Timestamp.getTime()，这里会偏 8 小时
            java.util.TimeZone.setDefault(java.util.TimeZone.getTimeZone("UTC"));
            java.sql.Timestamp timestamp = java.sql.Timestamp.valueOf("2026-12-01 00:30:00");
            long expected = LocalDateTime.of(2026, 12, 1, 0, 30)
                    .atZone(ZONE).toInstant().toEpochMilli();

            assertThat(SearchDocumentMapper.toEpochMillis(timestamp)).isEqualTo(expected);
        } finally {
            java.util.TimeZone.setDefault(original);
        }
    }

    private static Map<String, Object> row(String bigId, LocalDateTime time) {
        Map<String, Object> row = new LinkedHashMap<String, Object>();
        row.put("big_id", bigId);
        row.put("snapshottime", time);
        row.put("platenumber", "粤B12345");
        return row;
    }
}

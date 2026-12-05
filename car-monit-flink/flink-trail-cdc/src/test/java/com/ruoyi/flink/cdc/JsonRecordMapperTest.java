/*
 * @description Debezium 记录映射测试。这个用例是补出来的：CDC 曾经把整条信封 {schema,payload}
 *              直接当 payload 读，root.source 永远为 null，于是**每一条**真实变更都被判
 *              unmapped_record 丢进 DLQ——进程在跑、slot 在推进、ES 一条数据都没有。
 *              这里用真实 pgoutput 输出格式钉住「必须拆信封」这件事。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.cdc;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class JsonRecordMapperTest {

    private final JsonRecordMapper mapper = new JsonRecordMapper();

    /**
     * 与 pgoutput 实际输出同构：外层信封，内层 payload 才有 op/source/after。
     * DELETE 的行在 {@code before} 里（REPLICA IDENTITY 决定它只有主键），其余 op 在 {@code after}。
     */
    private static String envelope(String op, String row) {
        String before = "d".equals(op) ? row : "null";
        String after = "d".equals(op) ? "null" : row;
        return "{\"schema\":{\"type\":\"struct\",\"name\":\"dummy\"},\"payload\":{"
                + "\"before\":" + before + ","
                + "\"after\":" + after + ","
                + "\"source\":{\"table\":\"ods_lwzxsfsj_fee_records_01\",\"lsn\":146512345678,"
                + "\"ts_ms\":1796445000000},"
                + "\"op\":\"" + op + "\"}}";
    }

    /**
     * 真实 pgoutput 把 timestamp 输出成**数值**（MicroTimestamp，按 UTC 折算）。
     * 用字符串 fixture 会漏掉「CDC 比 JDBC 早 8 小时」这类缺陷，所以这里必须用数值。
     */
    @Test
    void mustUnwrapEnvelopeAndMapUpdate() throws Exception {
        ChangeEvent event = mapper.map(envelope("u",
                "{\"big_id\":\"B-1\",\"payfee\":12.5,\"transtime\":1796466180000000}"));

        assertThat(event).as("信封没拆开时这里会是 null，整条链路静默丢数").isNotNull();
        assertThat(event.getTable()).isEqualTo("fee");
        assertThat(event.getOperation()).isEqualTo("UPDATE");
        assertThat(event.getPrimaryKey()).isEqualTo("B-1");
        assertThat(event.getSourceSeq()).isEqualTo(146512345678L);
        assertThat(event.getSchemaVersion()).isEqualTo(2);
        // 1796466180000000 微秒 = Debezium 按 UTC 编码的「墙上时间 2026-12-05 10:23」；
        // DB 字面值其实是上海时间，正确 epoch 是 2026-12-05T02:23:00Z = 1796437380000（早 8h）
        assertThat(event.getEventTimeMillis()).isEqualTo(1796437380000L);
    }

    @Test
    void mustMapInsertAndDelete() throws Exception {
        ChangeEvent insert = mapper.map(envelope("c",
                "{\"big_id\":\"B-2\",\"payfee\":1.0,\"transtime\":1796474400000000}"));
        assertThat(insert).isNotNull();
        assertThat(insert.getOperation()).isEqualTo("INSERT");

        // USING INDEX 下 DELETE 只有主键，没有业务时间：必须仍能产出事件（按主键删全部月索引）
        ChangeEvent delete = mapper.map(envelope("d", "{\"big_id\":\"B-2\"}"));
        assertThat(delete).isNotNull();
        assertThat(delete.getOperation()).isEqualTo("DELETE");
        assertThat(delete.getPrimaryKey()).isEqualTo("B-2");
    }

    @Test
    void heartbeatMustNotBecomeEvent() throws Exception {
        // 心跳是 {schema:{name:Heartbeat}, payload:{ts_ms}}，没有 source，不能当成变更
        String heartbeat = "{\"schema\":{\"type\":\"struct\",\"name\":"
                + "\"io.debezium.connector.common.Heartbeat\",\"version\":1},"
                + "\"payload\":{\"ts_ms\":1796445315390}}";
        assertThat(mapper.map(heartbeat)).isNull();
    }

    @Test
    void unknownTableMustNotBecomeEvent() throws Exception {
        String other = "{\"schema\":{},\"payload\":{\"after\":{\"id\":\"X\"},"
                + "\"source\":{\"table\":\"some_other_table\",\"lsn\":1,\"ts_ms\":1},\"op\":\"c\"}}";
        assertThat(mapper.map(other)).isNull();
    }
}

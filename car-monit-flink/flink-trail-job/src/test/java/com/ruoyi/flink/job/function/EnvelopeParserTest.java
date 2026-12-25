/*
 * @description 信封解析测试。覆盖标准信封、遗留 {operationType,data} 信封、
 *              DELETE 拒绝、未知来源、缺车牌/缺时间等分支，确保坏消息进 DLQ 而不是污染轨迹。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.function;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.model.StandardEvent;
import com.ruoyi.flink.job.source.RawRecord;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class EnvelopeParserTest {

    private final EnvelopeParser parser = new EnvelopeParser(PipelineOptions.defaults());

    private RawRecord record(String json) {
        return new RawRecord(json, "device-raw-data", 0, 1L, System.currentTimeMillis());
    }

    @Test
    void shouldParseStandardEnvelope() throws Exception {
        String json = "{\"schemaVersion\":1,\"eventId\":\"e1\",\"pointUuid\":\"p1\",\"stateType\":\"GantryCapture\","
                + "\"plateRaw\":\"赣K05828\",\"locationCode\":\"gantryip:36.103.130.67\","
                + "\"payload\":{\"big_id\":\"154288684\",\"datauuid\":\"p1\",\"platenumber\":\"赣K05828\","
                + "\"snapshottime\":\"2025-09-08 22:36:23\",\"gantrycode\":\"G003536007000610010\","
                + "\"deviceip\":\"36.103.130.67\"}}";
        StandardEvent event = parser.parse(record(json));
        assertThat(event.isValid()).isTrue();
        assertThat(event.getStateType()).isEqualTo(StateType.GANTRY_CAPTURE);
        assertThat(event.getPlateKey()).isEqualTo("赣K05828");
        assertThat(event.getCaptureTime()).isEqualTo(java.time.Instant.parse("2025-09-08T14:36:23Z"));
        assertThat(event.getPointUuid()).isEqualTo("p1");
        assertThat(event.getLocationCode()).isEqualTo("gantryip:36.103.130.67");
    }

    @Test
    void shouldParseLegacyEnvelopeAndInferType() throws Exception {
        String json = "{\"operationType\":\"INSERT\",\"data\":{\"big_id\":\"9001\","
                + "\"vehicleplate\":\"赣B21E85_0\",\"transtime\":\"2026-01-02 10:00:00\","
                + "\"gantryid\":\"G001\",\"fee\":12.5}}";
        StandardEvent event = parser.parse(record(json));
        assertThat(event.getStateType()).isEqualTo(StateType.FEE_RECORD);
        assertThat(event.getPlateCore()).isEqualTo("赣B21E85");
        assertThat(event.getPlateColorCode()).isEqualTo("0");
        assertThat(event.getPlateKey()).isEqualTo("赣B21E85");
    }

    @Test
    void shouldRejectDeleteOperation() {
        String json = "{\"operationType\":\"DELETE\",\"data\":{\"big_id\":\"1\",\"transtime\":\"2026-01-02 10:00:00\"}}";
        assertThatThrownBy(() -> parser.parse(record(json)))
                .isInstanceOf(EnvelopeParser.ParseFailure.class)
                .hasFieldOrPropertyWithValue("code", "UNSUPPORTED_DELETE");
    }

    @Test
    void shouldRejectUnknownStateType() {
        assertThatThrownBy(() -> parser.parse(record("{\"stateType\":\"Whatever\",\"payload\":{}}")))
                .isInstanceOf(EnvelopeParser.ParseFailure.class)
                .hasFieldOrPropertyWithValue("code", "UNKNOWN_STATE_TYPE");
    }

    @Test
    void shouldMarkInvalidWhenPlateMissing() throws Exception {
        String json = "{\"stateType\":\"GantryCapture\",\"payload\":{\"big_id\":\"1\",\"datauuid\":\"p1\","
                + "\"platenumber\":\"无牌\",\"snapshottime\":\"2026-01-02 10:00:00\"}}";
        StandardEvent event = parser.parse(record(json));
        assertThat(event.isValid()).isFalse();
        assertThat(event.getErrorCode()).isEqualTo("INVALID_PLATE");
    }

    @Test
    void shouldMarkInvalidWhenTimeMissing() throws Exception {
        String json = "{\"stateType\":\"GantryCapture\",\"payload\":{\"big_id\":\"1\",\"datauuid\":\"p1\","
                + "\"platenumber\":\"赣A12345\"}}";
        StandardEvent event = parser.parse(record(json));
        assertThat(event.isValid()).isFalse();
        assertThat(event.getErrorCode()).isEqualTo("INVALID_TIME");
    }

    @Test
    void shouldFallbackToGantryCodeWhenDeviceIpBlank() throws Exception {
        String json = "{\"stateType\":\"GantryCapture\",\"payload\":{\"big_id\":\"1\",\"datauuid\":\"p2\","
                + "\"platenumber\":\"浙FFBN8N\",\"snapshottime\":\"2026-12-25 03:40:19\","
                + "\"gantrycode\":\"G005636022000710010\",\"deviceip\":\"\"}}";
        StandardEvent event = parser.parse(record(json));
        assertThat(event.isValid()).isTrue();
        assertThat(event.getLocationCode()).isEqualTo("gantry:G005636022000710010");
    }
}

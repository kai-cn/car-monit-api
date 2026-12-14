/*
 * @description IoTDA 上报端的纯逻辑测试：凭据推导与报文构造。
 *              凭据算法用 RFC 4231 的标准测试向量校验，而不是用「和实现一致」的自证方式——
 *              这样即使实现被改错，只要与标准不符就会被测出来。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.simulator.iotda;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.jdbc.Payload;
import com.ruoyi.flink.common.util.Json;
import com.ruoyi.flink.simulator.gen.SimEvent;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;

class IotdaMqttPublisherTest {

    private static final String DEVICE_ID = "6b1ebd29cbb0cf6bb9a07e1f_dev001";

    // ------------------------------------------------------------------
    // 凭据推导
    // ------------------------------------------------------------------

    @Test
    @DisplayName("HMAC-SHA256 与 RFC 4231 Test Case 2 一致")
    void hmacMatchesRfc4231() {
        // RFC 4231 §4.3: key="Jefe", data="what do ya want for nothing?"
        assertThat(IotdaMqttPublisher.hmacSha256Hex("Jefe", "what do ya want for nothing?"))
                .isEqualTo("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");
    }

    @Test
    @DisplayName("凭据格式：clientId={deviceId}_0_0_{UTC小时}，username=deviceId")
    void credentialFormat() {
        // 16:45 UTC = 次日 00:45 (+08:00)。用本地时间实现会得到 2026121400，从而暴露时区错误。
        IotdaMqttPublisher.Credentials cred = IotdaMqttPublisher.buildCredentials(
                DEVICE_ID, "secret", Instant.parse("2026-12-13T16:45:00Z"));

        assertThat(cred.timestamp()).isEqualTo("2026121316");
        assertThat(cred.clientId()).isEqualTo(DEVICE_ID + "_0_0_2026121316");
        assertThat(cred.username()).isEqualTo(DEVICE_ID);
        // HMAC 的 key 是时间戳、message 是设备密钥（顺序反直觉，这里固化下来）
        assertThat(cred.password()).isEqualTo(
                IotdaMqttPublisher.hmacSha256Hex("2026121316", "secret"));
        assertThat(cred.password()).hasSize(64).matches("^[0-9a-f]{64}$");
    }

    @Test
    @DisplayName("跨小时凭据必然不同，同一小时内保持一致")
    void credentialsRollPerHour() {
        Instant t1 = Instant.parse("2026-12-13T16:00:00Z");
        Instant t2 = Instant.parse("2026-12-13T16:59:59Z");
        Instant t3 = Instant.parse("2026-12-13T17:00:00Z");

        String c1 = IotdaMqttPublisher.buildCredentials(DEVICE_ID, "s", t1).clientId();
        String c2 = IotdaMqttPublisher.buildCredentials(DEVICE_ID, "s", t2).clientId();
        String c3 = IotdaMqttPublisher.buildCredentials(DEVICE_ID, "s", t3).clientId();

        assertThat(c1).isEqualTo(c2);
        assertThat(c1).isNotEqualTo(c3);
    }

    // ------------------------------------------------------------------
    // 报文构造
    // ------------------------------------------------------------------

    @Test
    @DisplayName("消息上报注入 service_id，原始业务字段一个不丢")
    void messageReportInjectsServiceId() {
        Payload payload = new Payload("test");
        payload.put("big_id", "9001");
        payload.put("gantrycode", "G000135001000100010");
        payload.put("platenumber", "赣B21E85");

        String json = IotdaMqttPublisher.toMessageReport(event(
                StateType.GANTRY_CAPTURE, "uuid-1", payload));
        JsonNode root = Json.readTree(json);

        assertThat(root.path("name").asText()).isEqualTo("GantryCapture");
        assertThat(root.path("id").asText()).isEqualTo("uuid-1");

        JsonNode content = root.path("content");
        assertThat(content.path("service_id").asText()).isEqualTo("GantryCapture");
        assertThat(content.path("big_id").asText()).isEqualTo("9001");
        assertThat(content.path("gantrycode").asText()).isEqualTo("G000135001000100010");
        assertThat(content.path("platenumber").asText()).isEqualTo("赣B21E85");
    }

    @Test
    @DisplayName("原始 payload 不带 datasource 的类型，靠注入的 service_id 也能识别")
    void messageReportCoversTypesWithoutDatasource() {
        // 服务区抓拍的现网字段里既没有 datasource 也没有 service_id
        Payload payload = new Payload("test");
        payload.put("datauuid", "uuid-sa-1");
        payload.put("plateno", "赣B21E85");
        payload.put("ipaddress", "10.3.3.3");

        String json = IotdaMqttPublisher.toMessageReport(event(
                StateType.SERVICE_AREA_CAPTURE, "uuid-sa-1", payload));

        assertThat(Json.readTree(json).path("content").path("service_id").asText())
                .isEqualTo("ServiceAreaCapture");
        assertThat(Json.readTree(json).path("content").has("datasource")).isFalse();
    }

    @Test
    @DisplayName("不修改原事件 payload（避免同一事件被二次上报时字段漂移）")
    void doesNotMutateSourcePayload() {
        Payload payload = new Payload("test");
        payload.put("datauuid", "uuid-1");

        IotdaMqttPublisher.toMessageReport(event(StateType.GANTRY_CAPTURE, "uuid-1", payload));

        assertThat(payload.containsKey("service_id")).isFalse();
        assertThat(payload.size()).isEqualTo(1);
    }

    private static SimEvent event(StateType type, String sourceKey, Payload payload) {
        SimEvent event = new SimEvent();
        event.setStateType(type);
        event.setSourceKey(sourceKey);
        event.setPayload(payload);
        return event;
    }
}

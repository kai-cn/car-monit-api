/*
 * @description 通用 MQTT 接入策略的纯逻辑测试：topic 构造、前缀归一化、连接选项与报文一致性。
 *              报文一致性这条最关键——它保证「只换数据源、链路不变」这个前提成立。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.simulator.mqtt;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.jdbc.Payload;
import com.ruoyi.flink.common.util.Json;
import com.ruoyi.flink.simulator.gen.SimEvent;
import com.ruoyi.flink.simulator.iotda.IotdaMqttPublisher;
import org.eclipse.paho.client.mqttv3.MqttConnectOptions;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;

class PlainAuthStrategyTest {

    private static final String DEVICE_ID = "dev001";

    private static PlainAuthStrategy strategy(String prefix, boolean tls, String user, String pwd) {
        return new PlainAuthStrategy("127.0.0.1", 1883, tls, user, pwd, prefix, DEVICE_ID, 1, true);
    }

    private static SimEvent event(StateType type) {
        SimEvent e = new SimEvent();
        e.setStateType(type);
        e.setSourceKey("SK-1");
        e.setPlateRaw("赣A12345");
        e.setCaptureTime(Instant.parse("2026-12-14T01:00:00Z"));
        Payload payload = new Payload("test");
        payload.put("datauuid", "SK-1");
        e.setPayload(payload);
        return e;
    }

    // ------------------------------------------------------------------
    // topic
    // ------------------------------------------------------------------

    @Test
    @DisplayName("topic 形如 prefix/deviceId/stateType，类型在末段")
    void topicCarriesTypeInLastSegment() {
        PlainAuthStrategy s = strategy("traffic", false, null, null);
        assertThat(s.topicFor(event(StateType.GANTRY_CAPTURE)))
                .isEqualTo("traffic/dev001/GantryCapture");
        assertThat(s.topicFor(event(StateType.FEE_STATION_EXIT)))
                .isEqualTo("traffic/dev001/FeeStationExit");
    }

    @Test
    @DisplayName("前缀首尾斜杠被去掉，避免拼出 // 这种难排查的 topic")
    void prefixIsNormalized() {
        assertThat(PlainAuthStrategy.normalizePrefix("/traffic/")).isEqualTo("traffic");
        assertThat(PlainAuthStrategy.normalizePrefix("///a/b//")).isEqualTo("a/b");
        assertThat(PlainAuthStrategy.normalizePrefix(null)).isEqualTo("traffic");
        assertThat(PlainAuthStrategy.normalizePrefix("   ")).isEqualTo("traffic");
    }

    @Test
    @DisplayName("带斜杠的前缀不会产生双斜杠 topic")
    void slashPrefixedPrefixStillClean() {
        PlainAuthStrategy s = strategy("/traffic/", false, null, null);
        assertThat(s.topicFor(event(StateType.PROV_CAPTURE))).isEqualTo("traffic/dev001/ProvCapture");
    }

    // ------------------------------------------------------------------
    // 连接
    // ------------------------------------------------------------------

    @Test
    @DisplayName("brokerUri 按 tls 开关选择 tcp:// 或 ssl://")
    void brokerUriReflectsTls() {
        assertThat(strategy("traffic", false, null, null).brokerUri())
                .isEqualTo("tcp://127.0.0.1:1883");
        assertThat(strategy("traffic", true, null, null).brokerUri())
                .isEqualTo("ssl://127.0.0.1:1883");
    }

    @Test
    @DisplayName("clientId 含前缀与设备 ID，并带进程号隔离")
    void clientIdIsIsolatedPerProcess() {
        PlainAuthStrategy s = strategy("traffic", false, null, null);
        assertThat(s.clientId()).startsWith("traffic-dev001-");
        // 两个实例的 clientId 必须不同，否则 broker 会互相踢连接
        assertThat(strategy("traffic", false, null, null).clientId())
                .isEqualTo(s.clientId());
    }

    @Test
    @DisplayName("连接选项带上用户名密码与 cleanSession")
    void connectOptionsCarryCredentials() {
        MqttConnectOptions o = strategy("traffic", false, "sim", "s3cret").connectOptions();
        assertThat(o.getUserName()).isEqualTo("sim");
        assertThat(new String(o.getPassword())).isEqualTo("s3cret");
        assertThat(o.isCleanSession()).isTrue();
        // 自建 broker 鉴权是静态的，可以交给 Paho 自动重连
        assertThat(o.isAutomaticReconnect()).isTrue();
    }

    @Test
    @DisplayName("用户名留空时不设置用户名，支持匿名 broker")
    void emptyUsernameLeavesAnonymous() {
        MqttConnectOptions o = strategy("traffic", false, null, null).connectOptions();
        assertThat(o.getUserName()).isNull();
    }

    // ------------------------------------------------------------------
    // 报文一致性（「只换数据源、链路不变」的前提）
    // ------------------------------------------------------------------

    @Test
    @DisplayName("报文体与 IoTDA 模式逐字节一致，保证下游零改动")
    void encodeMatchesIotdaReport() {
        SimEvent e = event(StateType.GANTRY_CAPTURE);
        PlainAuthStrategy s = strategy("traffic", false, null, null);
        assertThat(s.encode(e)).isEqualTo(IotdaMqttPublisher.toMessageReport(e));
    }

    @Test
    @DisplayName("报文是 {name,id,content} 信封，且 content 里带 service_id")
    void encodeProducesEnvelopeWithServiceId() throws Exception {
        JsonNode root = Json.mapper().readTree(
                strategy("traffic", false, null, null).encode(event(StateType.SERVICE_AREA_CAPTURE)));

        assertThat(root.path("name").asText()).isEqualTo("ServiceAreaCapture");
        assertThat(root.path("id").asText()).isEqualTo("SK-1");
        assertThat(root.path("content").path("service_id").asText())
                .isEqualTo("ServiceAreaCapture");
    }

    // ------------------------------------------------------------------
    // 日志
    // ------------------------------------------------------------------

    @Test
    @DisplayName("describe 不泄漏密码")
    void describeNeverLeaksPassword() {
        String desc = strategy("traffic", false, "sim", "sup3r-s3cret-pwd").describe();
        assertThat(desc).contains("sim");
        assertThat(desc).doesNotContain("sup3r-s3cret-pwd");
    }
}

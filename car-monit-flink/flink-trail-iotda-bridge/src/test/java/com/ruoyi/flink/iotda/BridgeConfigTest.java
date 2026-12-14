/*
 * @description 桥接配置解析测试。重点覆盖两条容易静默出错的路径：
 *              必填项缺失是否一次报全、非法 sink 值是否拒绝而不是悄悄退回默认。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.util.LinkedHashMap;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class BridgeConfigTest {

    /** 测试期间设置过的系统属性，结束后必须清掉，避免污染同 JVM 的其他测试。 */
    private final Map<String, String> touched = new LinkedHashMap<String, String>();

    @AfterEach
    void clearProperties() {
        for (String key : touched.keySet()) {
            System.clearProperty(key);
        }
        touched.clear();
    }

    private void set(String key, String value) {
        touched.put(key, value);
        System.setProperty(key, value);
    }

    private void setMinimalValid() {
        set("iotda.uucid", "test-uucid");
        set("iotda.access.key", "test-ak");
        set("iotda.access.code", "test-ac");
    }

    @Test
    @DisplayName("最小必填项齐全即可构建，AMQP 地址由 UUCID + region 拼出")
    void buildsWithMinimalInput() {
        setMinimalValid();

        BridgeConfig config = BridgeConfig.fromEnv();

        assertThat(config.amqpUrl()).isEqualTo(
                "amqps://test-uucid.iot-amqps.cn-north-4.myhuaweicloud.com:5671"
                        + "?amqp.vhost=default&amqp.idleTimeout=8000&amqp.saslMechanisms=PLAIN");
        assertThat(config.queueName()).isEqualTo("amqp-mqtt-raw-data");
        assertThat(config.kafkaTopic()).isEqualTo("traffic.raw.v1");
        assertThat(config.sinkType()).isEqualTo("kafka");
        assertThat(config.autoAck()).isFalse();
    }

    @Test
    @DisplayName("给了完整 AMQP URL 时优先用它，UUCID 可以不给")
    void explicitUrlOverridesUucid() {
        set("iotda.amqp.url", "amqps://custom.example.com:5671");
        set("iotda.access.key", "test-ak");
        set("iotda.access.code", "test-ac");

        assertThat(BridgeConfig.fromEnv().amqpUrl())
                .startsWith("amqps://custom.example.com:5671");
    }

    // ------------------------------------------------------------------
    // 接入地址归一化：控制台复制出来的是裸域名
    // ------------------------------------------------------------------

    @Test
    @DisplayName("裸域名补 scheme、端口与固定参数")
    void normalizesBareHost() {
        assertThat(BridgeConfig.normalizeAmqpUrl(
                "e4f7c293dc.st1.iotda-app.cn-north-4.myhuaweicloud.com"))
                .isEqualTo("amqps://e4f7c293dc.st1.iotda-app.cn-north-4.myhuaweicloud.com:5671"
                        + "?amqp.vhost=default&amqp.idleTimeout=8000&amqp.saslMechanisms=PLAIN");
    }

    @Test
    @DisplayName("已带端口时不重复补端口")
    void keepsExplicitPort() {
        assertThat(BridgeConfig.normalizeAmqpUrl("amqps://h.example.com:5671"))
                .startsWith("amqps://h.example.com:5671?");
        assertThat(BridgeConfig.normalizeAmqpUrl("amqps://h.example.com:5671"))
                .doesNotContain("5671:5671");
    }

    @Test
    @DisplayName("已带参数的完整连接串原样使用，不做任何改写")
    void leavesCompleteUrlUntouched() {
        String complete = "amqps://h.example.com:5671?amqp.vhost=default&amqp.idleTimeout=8000";
        assertThat(BridgeConfig.normalizeAmqpUrl(complete)).isEqualTo(complete);
    }

    @Test
    @DisplayName("尾部斜杠被去掉")
    void stripsTrailingSlash() {
        assertThat(BridgeConfig.normalizeAmqpUrl("amqps://h.example.com:5671/"))
                .startsWith("amqps://h.example.com:5671?");
    }

    @Test
    @DisplayName("IOTDA_AMQP_HOST 与 IOTDA_AMQP_URL 等价")
    void acceptsHostInsteadOfUrl() {
        set("iotda.amqp.host", "e4f7c293dc.st1.iotda-app.cn-north-4.myhuaweicloud.com");
        set("iotda.access.key", "test-ak");
        set("iotda.access.code", "test-ac");

        assertThat(BridgeConfig.fromEnv().amqpUrl())
                .startsWith("amqps://e4f7c293dc.st1.iotda-app.cn-north-4.myhuaweicloud.com:5671?");
    }

    @Test
    @DisplayName("缺多个必填项时一次报全，不让人逐个试错")
    void reportsAllMissingAtOnce() {
        assertThatThrownBy(BridgeConfig::fromEnv)
                .isInstanceOf(IllegalStateException.class)
                .hasMessageContaining("IOTDA_ACCESS_KEY")
                .hasMessageContaining("IOTDA_ACCESS_CODE")
                .hasMessageContaining("IOTDA_UUCID");
    }

    @Test
    @DisplayName("非法 sink 值直接拒绝，不能悄悄退回 kafka")
    void rejectsUnknownSink() {
        setMinimalValid();
        set("iotda.sink", "kafak");

        assertThatThrownBy(BridgeConfig::fromEnv)
                .isInstanceOf(IllegalStateException.class)
                .hasMessageContaining("IOTDA_SINK")
                .hasMessageContaining("kafak");
    }

    @Test
    @DisplayName("sink 取值大小写不敏感")
    void sinkIsCaseInsensitive() {
        setMinimalValid();
        set("iotda.sink", "STDOUT");

        assertThat(BridgeConfig.fromEnv().sinkType()).isEqualTo("stdout");
    }

    @Test
    @DisplayName("AMQP 用户名格式为 accessKey=...|timestamp=...")
    void buildsAmqpUsername() {
        setMinimalValid();

        assertThat(BridgeConfig.fromEnv().buildUsername(1797208664455L))
                .isEqualTo("accessKey=test-ak|timestamp=1797208664455");
    }

    @Test
    @DisplayName("describe() 对凭据脱敏")
    void masksCredentials() {
        setMinimalValid();
        set("iotda.access.code", "abcdef123456");

        String text = BridgeConfig.fromEnv().describe();

        assertThat(text).doesNotContain("test-ak").doesNotContain("abcdef123456");
        assertThat(text).contains("ab****56");
    }

    // ------------------------------------------------------------------
    // 输入源切换（amqp / mqtt）
    // ------------------------------------------------------------------

    @Test
    @DisplayName("默认输入源是 amqp，保持既有部署零改动")
    void defaultSourceIsAmqp() {
        setMinimalValid();

        assertThat(BridgeConfig.fromEnv().sourceType()).isEqualTo("amqp");
    }

    @Test
    @DisplayName("mqtt 模式不要求 AMQP 凭证——否则切过去反而起不来")
    void mqttModeSkipsAmqpCredentials() {
        set("iotda.source", "mqtt");
        // 故意不设任何 IOTDA_ACCESS_* / AMQP 地址
        BridgeConfig config = BridgeConfig.fromEnv();

        assertThat(config.sourceType()).isEqualTo("mqtt");
        assertThat(config.mqtt().host).isEqualTo("127.0.0.1");
        assertThat(config.mqtt().port).isEqualTo(1883);
        assertThat(config.mqtt().topicPrefix).isEqualTo("traffic");
    }

    @Test
    @DisplayName("mqtt 模式读取自建 broker 配置")
    void mqttModeReadsBrokerOptions() {
        set("iotda.source", "mqtt");
        set("mqtt.host", "mosquitto");
        set("mqtt.port", "1884");
        set("mqtt.username", "sim");
        set("mqtt.password", "s3cret");
        set("mqtt.topic.prefix", "traffic");
        set("mqtt.qos", "1");

        BridgeConfig.MqttOptions mqtt = BridgeConfig.fromEnv().mqtt();

        assertThat(mqtt.brokerUri()).isEqualTo("tcp://mosquitto:1884");
        assertThat(mqtt.subscription()).isEqualTo("traffic/+/+");
        assertThat(mqtt.username).isEqualTo("sim");
    }

    @Test
    @DisplayName("mqtt.tls=true 时连接串走 ssl://")
    void mqttTlsUsesSslScheme() {
        set("iotda.source", "mqtt");
        set("mqtt.host", "broker");
        set("mqtt.port", "8883");
        set("mqtt.tls", "true");

        assertThat(BridgeConfig.fromEnv().mqtt().brokerUri()).isEqualTo("ssl://broker:8883");
    }

    @Test
    @DisplayName("非法 source 直接拒绝，不静默退回 amqp")
    void rejectsUnknownSource() {
        setMinimalValid();
        set("iotda.source", "kafka");

        assertThatThrownBy(BridgeConfig::fromEnv)
                .isInstanceOf(IllegalStateException.class)
                .hasMessageContaining("IOTDA_SOURCE");
    }

    @Test
    @DisplayName("mqtt 模式下 describe() 不泄漏 broker 密码")
    void mqttDescribeHidesPassword() {
        set("iotda.source", "mqtt");
        set("mqtt.username", "sim");
        set("mqtt.password", "sup3r-s3cret");

        String text = BridgeConfig.fromEnv().describe();

        assertThat(text).contains("source=mqtt").contains("sim");
        assertThat(text).doesNotContain("sup3r-s3cret");
    }
}

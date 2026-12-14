/*
 * @description 通用 MQTT 的鉴权与 topic 策略。把「连哪个 broker、用什么身份、发到哪个 topic」
 *              从发布器里拆出来，使同一份发布循环能适配不同 broker。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.simulator.mqtt;

import com.ruoyi.flink.simulator.gen.SimEvent;
import org.eclipse.paho.client.mqttv3.MqttConnectOptions;

/**
 * MQTT 接入策略。
 *
 * <p>IoTDA 的鉴权是「clientId 拼时间戳 + HMAC 算密码 + 固定 topic」，自建 broker 通常是
 * 「用户名密码 + 每类事件一个 topic」。差异全部收敛到本接口的实现里，
 * 发布循环只认 {@link EventPublisher}。</p>
 */
public interface MqttAuthStrategy {

    /** 服务端 URI，形如 {@code tcp://127.0.0.1:1883} 或 {@code ssl://host:8883}。 */
    String brokerUri();

    /** 本次连接使用的 clientId。 */
    String clientId();

    /** 连接选项（用户名、密码、TLS、cleanSession 等）。 */
    MqttConnectOptions connectOptions();

    /**
     * 某条事件应发布到的 topic。
     *
     * <p>通用 MQTT 把事件类型放在 topic 末段，桥接订阅 {@code prefix/+/+} 即可从
     * topic 直接取到类型，不必再依赖报文里的类型提示。</p>
     */
    String topicFor(SimEvent event);

    /** 把事件编码成报文体。 */
    String encode(SimEvent event);

    /** 发布使用的 QoS。 */
    int qos();

    /** 供日志展示的一句话描述（不得包含密码）。 */
    String describe();
}
